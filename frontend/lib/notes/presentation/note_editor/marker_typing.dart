import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../domain/checklist_view.dart';
import '../../domain/list_marker.dart';

/// The automatic edits a list marker is made of, and the pending edit the
/// backspace after one takes back.
///
/// **The whole feature is one idea: an automatic edit, atomic and undoable by
/// the backspace that immediately follows it.** There are three of them —
/// `*` transformed into a bullet on the space, a marked line continued on
/// return, and a line holding nothing but its marker ending the list — and
/// each is a single transaction, so an ordinary undo takes the marker and the
/// renumbering it caused back together.
///
/// **The pending edit lives here and never in the document.** It is armed by
/// an automatic edit and disarmed by the next transaction that is not that
/// edit's own, which is an identity check on the transaction object rather
/// than a guess about what the document now looks like: type a character and
/// delete it again and the document reads the same, so a pending edit
/// validated by re-reading it would re-arm itself. Nothing about any of this
/// reaches `content_json`.
///
/// **A backspace arrives by two routes and both are answered.** A hardware
/// key reaches the app's own `commandShortcutEvents` ([undoCommand]); a soft
/// keyboard's delete does not reach that list at all and goes through the
/// editor's IME path instead, which is why there is also an
/// [AppFlowyKeyboardServiceInterceptor] ([interceptor]) delegating to the
/// same rule (`frontend/doc/architecture/editor-screen.md`).
///
/// **Everything here is held while the note is showing its checkboxes** —
/// the transform, the continuation and the undo alike — so a checklist never
/// grows a marker (`doc/adr/0007-checklists-are-a-view.md`).
///
/// Owned by the screen for as long as it is open, and pointed at the
/// session's current `EditorState` through [follow]: a version arriving under
/// a live editor replaces that state, and with it the keyboard service this
/// registers against (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
class MarkerTyping {
  EditorState? _editorState;
  StreamSubscription<EditorTransactionValue>? _transactions;
  AppFlowyKeyboardService? _intercepting;
  _PendingEdit? _pending;

  /// The space that turns `* ` into `• `.
  late final CharacterShortcutEvent transform = CharacterShortcutEvent(
    key: 'transform an asterisk into a bullet',
    character: ' ',
    handler: _transformTheAsterisk,
  );

  /// The return that writes the next marker on the next line.
  late final CharacterShortcutEvent continuation = CharacterShortcutEvent(
    key: 'continue a marked line',
    character: '\n',
    handler: _continueTheMarkedLine,
  );

  /// The backspace that takes the last automatic edit back, on a hardware
  /// keyboard.
  ///
  /// It shadows the packaged `backspaceCommand`, so it carries that command's
  /// keys exactly: anything it does not answer falls through to it.
  late final CommandShortcutEvent undoCommand = CommandShortcutEvent(
    key: 'undo the automatic marker edit',
    getDescription: null,
    command: 'backspace, shift+backspace',
    handler: _undoFromAKey,
  );

  /// The same backspace, on the route a soft keyboard takes.
  late final AppFlowyKeyboardServiceInterceptor interceptor =
      _DeleteInterceptor(this);

  /// Points this at [editorState] and forgets whatever was pending.
  ///
  /// Called again whenever the session swaps its state: the pending edit
  /// described a document this note no longer has, and the keyboard service
  /// it was registered with went with it.
  void follow(EditorState editorState) {
    if (identical(editorState, _editorState)) return;
    _stopIntercepting();
    unawaited(_transactions?.cancel());
    _pending = null;
    _editorState = editorState;
    _transactions = editorState.transactionStream.listen(_onTransaction);
  }

  void dispose() {
    _stopIntercepting();
    unawaited(_transactions?.cancel());
    _transactions = null;
    _pending = null;
    _editorState = null;
  }

  /// Whether a backspace right now would undo an automatic edit rather than
  /// delete a character.
  ///
  /// The caret has to still be where the edit left it. Nothing else moves it
  /// without a transaction, so this is what separates "immediately after"
  /// from a tap onto another line and a backspace there.
  bool _undoIsPending(EditorState editorState) {
    final pending = _pending;
    return pending != null &&
        identical(editorState, _editorState) &&
        !ChecklistView(editorState).isShowing &&
        pending.isUnderTheCaretOf(editorState);
  }

  Future<void> _undoTheAutomaticEdit(EditorState editorState) async {
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    final transaction = editorState.transaction;
    pending.revert(transaction);
    await editorState.apply(transaction);
  }

  KeyEventResult _undoFromAKey(EditorState editorState) {
    if (!_undoIsPending(editorState)) return KeyEventResult.ignored;
    unawaited(_undoTheAutomaticEdit(editorState));
    return KeyEventResult.handled;
  }

  /// Rewrites `*` into `• ` on the space typed after it.
  ///
  /// The only automatic edit that changes what the user typed, and the reason
  /// the document stores the glyph: Keep transforms on the space and the line
  /// reads `• ` from then on.
  Future<bool> _transformTheAsterisk(EditorState editorState) async {
    final line = _CaretLine.of(editorState);
    if (line == null || ChecklistView(editorState).isShowing) return false;
    if (!ListMarker.transforms(line.textBeforeTheCaret)) return false;
    final node = line.node;
    final bullet = ListMarker.bullet.text;
    final transaction = editorState.transaction
      ..replaceText(node, 0, line.caret, bullet)
      ..afterSelection = _caretAt(node, bullet.length);
    await editorState.apply(transaction);
    _arm(
      _PendingEdit(
        armedBy: transaction,
        line: node,
        caret: bullet.length,
        // The asterisk *and* the space that triggered it: undoing the
        // transformation puts back what the line would read if nothing had
        // happened, which is why a second backspace leaves `*`.
        revert: (transaction) => transaction
          ..replaceText(node, 0, bullet.length, '${ListMarker.asterisk} ')
          ..afterSelection = _caretAt(node, 2),
      ),
    );
    return true;
  }

  /// Answers return on a marked line: the tail becomes the next item.
  Future<bool> _continueTheMarkedLine(EditorState editorState) async {
    // Shift+return puts a break inside the line rather than starting one, so
    // it is not a continuation and the editor's own handling has it.
    if (HardwareKeyboard.instance.isShiftPressed) return false;
    final line = _CaretLine.of(editorState);
    if (line == null || ChecklistView(editorState).isShowing) return false;
    final marker = ListMarker.of(line.text);
    if (marker == null) return false;
    if (line.text == marker.text) {
      if (line.caret != line.text.length) return false;
      return _endTheList(editorState, line, marker);
    }
    // At or before the marker's end the tail still carries the marker, and a
    // tail given a second one reads `• • milk`. That is an ordinary new line.
    if (line.caret <= marker.text.length) return false;
    return _splitTheItem(editorState, line, marker);
  }

  /// Takes the marker off a line holding nothing else, and inserts no line.
  ///
  /// Which is how a list ends: return on an empty item stops the list rather
  /// than adding another one to it. It arms nothing — a backspace that put
  /// the marker back would leave no way out of the list at all.
  Future<bool> _endTheList(
    EditorState editorState,
    _CaretLine line,
    ListMarker marker,
  ) async {
    final transaction = editorState.transaction
      ..deleteText(line.node, 0, marker.text.length)
      ..afterSelection = _caretAt(line.node, 0);
    await editorState.apply(transaction);
    return true;
  }

  /// Splits a marked line at the caret and gives the tail the next marker.
  ///
  /// One transaction, the renumbering of the lines below included, so one
  /// undo takes the whole of it back.
  Future<bool> _splitTheItem(
    EditorState editorState,
    _CaretLine line,
    ListMarker marker,
  ) async {
    final node = line.node;
    final next = marker.next;
    final tail = node.children.toList(growable: false);
    final item = paragraphNode(
      delta: (Delta()..insert(next.text)) + line.delta.slice(line.caret),
      children: tail,
    );
    final at = node.path.next;
    final transaction = editorState.transaction
      ..deleteText(node, line.caret, line.delta.length - line.caret);
    if (tail.isNotEmpty) transaction.deleteNodes(tail);
    // Not deep-copied, so the node this arms its revert against is the very
    // one the document ends up holding.
    transaction.insertNode(at, item, deepCopy: false);
    final shifted = _renumber(transaction, after: node, by: 1);
    transaction.afterSelection = Selection.collapsed(
      Position(path: at, offset: next.text.length),
    );
    await editorState.apply(transaction);
    _arm(
      _PendingEdit(
        armedBy: transaction,
        line: item,
        caret: next.text.length,
        // The line stays and loses its marker, which is what Keep does: one
        // backspace empties the new item without removing it.
        revert: (transaction) {
          transaction.deleteText(item, 0, next.text.length);
          _shiftBack(transaction, shifted);
          transaction.afterSelection = _caretAt(item, 0);
        },
      ),
    );
    return true;
  }

  /// Counts every numbered line below [after] one further on, and says which
  /// lines it moved and what they read before.
  List<_Shifted> _renumber(
    Transaction transaction, {
    required Node after,
    required int by,
  }) {
    final siblings = after.parent?.children;
    if (siblings == null) return const [];
    final index = siblings.indexOf(after);
    if (index < 0) return const [];
    final below = siblings.skip(index + 1).toList(growable: false);
    final run = ListMarker.numberedRunIn(
      below.map((node) => node.delta?.toPlainText() ?? ''),
    );
    return [
      for (var line = 0; line < run.length; line++)
        _shift(transaction, below[line], from: run[line], by: by),
    ];
  }

  _Shifted _shift(
    Transaction transaction,
    Node node, {
    required ListMarker from,
    required int by,
  }) {
    final to = from.shiftedBy(by);
    transaction.replaceText(node, 0, from.text.length, to.text);
    return _Shifted(node, from: from, to: to);
  }

  /// Puts every renumbered line back to the marker it carried.
  ///
  /// Read off what the shift wrote rather than counted again: `9. ` became
  /// `10. `, so what has to be replaced is four characters and not three.
  void _shiftBack(Transaction transaction, List<_Shifted> shifted) {
    for (final line in shifted) {
      transaction.replaceText(
        line.node,
        0,
        line.to.text.length,
        line.from.text,
      );
    }
  }

  /// Holds [pending] until the next transaction that is not its own, and
  /// makes sure the soft keyboard's delete is being watched.
  ///
  /// **The interceptor is registered here rather than when the screen opens.**
  /// The keyboard service is reached through a `GlobalKey` that belongs to
  /// the `EditorState`, so it is null until the editor has been laid out and
  /// it is replaced whole when a version arrives under a live editor. An
  /// automatic edit is the one moment both are answered: the user has just
  /// typed into this editor, so its service exists and is the current one.
  void _arm(_PendingEdit pending) {
    _pending = pending;
    final service = _editorState?.service.keyboardService;
    if (service == null || identical(service, _intercepting)) return;
    _stopIntercepting();
    service.registerInterceptor(interceptor);
    _intercepting = service;
  }

  void _stopIntercepting() {
    _intercepting?.unregisterInterceptor(interceptor);
    _intercepting = null;
  }

  void _onTransaction(EditorTransactionValue value) {
    final (time, transaction, _) = value;
    if (time != TransactionTime.after) return;
    if (identical(transaction, _pending?.armedBy)) return;
    _pending = null;
  }

  static Selection _caretAt(Node node, int offset) =>
      Selection.collapsed(Position(path: node.path, offset: offset));
}

/// An automatic edit the very next backspace takes back.
class _PendingEdit {
  const _PendingEdit({
    required this.armedBy,
    required this.line,
    required this.caret,
    required this.revert,
  });

  /// The transaction that made the edit, and the one transaction that does
  /// not disarm it.
  final Transaction armedBy;

  /// The line the caret has to still be on, held as the node rather than as
  /// a path: a renumbering below moves neither, but a later edit above moves
  /// the path alone.
  final Node line;

  final int caret;

  /// What undoing the edit writes, into a transaction of its own.
  final void Function(Transaction transaction) revert;

  bool isUnderTheCaretOf(EditorState editorState) {
    final selection = editorState.selection;
    if (selection == null || !selection.isCollapsed) return false;
    if (line.parent == null) return false;
    return selection.start.offset == caret &&
        selection.start.path.equals(line.path);
  }
}

/// A line renumbered by an automatic edit, and what it read before.
class _Shifted {
  const _Shifted(this.node, {required this.from, required this.to});

  final Node node;
  final ListMarker from;
  final ListMarker to;
}

/// The line the caret is collapsed on, and nothing when it is on none.
class _CaretLine {
  const _CaretLine(this.node, this.delta, this.caret);

  final Node node;
  final Delta delta;
  final int caret;

  static _CaretLine? of(EditorState editorState) {
    final selection = editorState.selection;
    if (selection == null || !selection.isCollapsed) return null;
    final node = editorState.getNodeAtPath(selection.start.path);
    final delta = node?.delta;
    if (node == null || delta == null) return null;
    return _CaretLine(node, delta, selection.start.offset);
  }

  String get text => delta.toPlainText();

  String get textBeforeTheCaret => text.substring(0, caret);
}

/// The soft keyboard's delete, which never reaches `commandShortcutEvents`.
///
/// The editor consults its interceptors before its own IME handling, so this
/// is the published seam for the same rule rather than a replaced service
/// (`doc/adr/0006-appflowy-editor-stays.md`).
class _DeleteInterceptor extends AppFlowyKeyboardServiceInterceptor {
  _DeleteInterceptor(this._marker);

  final MarkerTyping _marker;

  @override
  Future<bool> interceptDelete(
    TextEditingDeltaDeletion deletion,
    EditorState editorState,
  ) async {
    if (!_marker._undoIsPending(editorState)) return false;
    await _marker._undoTheAutomaticEdit(editorState);
    return true;
  }
}
