import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';

/// The checked section as the screen sees it: whether it is folded away, and
/// the signal that tells every line to look at the note again.
///
/// **The collapse is the screen's and never the note's.** It is not written
/// to the document, so it does not sync, it is not undoable, and reopening
/// the note shows the section expanded. Google Keep's is the same: a fold in
/// front of the reader, not a property of what they wrote.
///
/// **It notifies on every transaction**, which is what the wrapper each line
/// is drawn inside needs. A tick changes which line the section's header
/// belongs above and which lines are drawn a copy of their parent, and that
/// wrapper sits *outside* the `Consumer<Node>` a block is built inside — so a
/// tick that notified only its own line would leave every other line's
/// wrapper deciding what it decided last time
/// (`frontend/doc/architecture/editor-screen.md`).
///
/// Owned by the editor screen for its lifetime and handed to the wrapper,
/// which is what makes the fold survive the note being scrolled — and what
/// makes it end when the note is closed.
class CheckedSection extends ChangeNotifier {
  bool get isCollapsed => _isCollapsed;
  bool _isCollapsed = false;

  EditorState? _editorState;
  StreamSubscription<EditorTransactionValue>? _transactions;

  /// Folds the ticked lines away, or brings them back.
  void toggle() {
    _isCollapsed = !_isCollapsed;
    notifyListeners();
  }

  /// Listens to [editorState] instead of whatever it was listening to.
  ///
  /// A version arriving from the account replaces the whole editor state, and
  /// a subscription to the old one would go quiet without saying so
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). The fold
  /// itself is deliberately kept: it is what the reader last asked for, and
  /// the note under it is still the same note.
  void follow(EditorState editorState) {
    if (identical(_editorState, editorState)) return;
    _editorState = editorState;
    unawaited(_transactions?.cancel());
    _transactions = editorState.transactionStream.listen((value) {
      final (time, _, _) = value;
      if (time == TransactionTime.after) notifyListeners();
    });
  }

  @override
  void dispose() {
    unawaited(_transactions?.cancel());
    super.dispose();
  }
}
