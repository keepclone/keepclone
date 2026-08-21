import 'package:freezed_annotation/freezed_annotation.dart';

import '../../domain/note_copy_mark.dart';
import '../../domain/note_list_item.dart';

part '../../../_gen/notes/presentation/conflict_review/conflict_review_state.freezed.dart';

/// Which of the review's three shapes is on screen.
///
/// One value rather than a set of booleans, because the three are mutually
/// exclusive and a screen that could be two of them at once is a screen with
/// two answers to "what am I looking at".
enum ConflictReviewStatus {
  /// Nothing has arrived from the database yet.
  loading,

  /// Both sides are here: the comparison and its three outcomes.
  comparing,

  /// The copy alone, and what happened to what it came from. Every
  /// `deletedElsewhere` copy is here by construction, and a conflict copy
  /// lands here once the note it forked off is trashed or purged.
  dangling,

  /// There is nothing left to review. Either this was resolved — here, or on
  /// another device while the screen was open — or the copy is gone.
  gone,
}

/// What the conflict review shows.
@freezed
abstract class ConflictReviewState with _$ConflictReviewState {
  const factory ConflictReviewState({
    required ConflictReviewStatus status,

    /// The conflict this screen is about, or null once there is none.
    NoteCopyMark? mark,

    /// The copy: the edit that had not been sent when the two sides
    /// diverged.
    NoteListItem? mine,

    /// The note the copy forked off, while it is still there to compare
    /// against. Null exactly when [ConflictReviewStatus.dangling].
    NoteListItem? theirs,
  }) = _ConflictReviewState;

  const ConflictReviewState._();

  /// The starting state, before the marks stream has said anything.
  static const ConflictReviewState loading = ConflictReviewState(
    status: ConflictReviewStatus.loading,
  );

  /// Whether the screen has done its job and should get out of the way.
  bool get isFinished => status == ConflictReviewStatus.gone;
}
