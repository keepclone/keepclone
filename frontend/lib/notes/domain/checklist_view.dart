import 'package:appflowy_editor/appflowy_editor.dart';

/// Checkboxes as a rendering mode over one note, and the commands that
/// change it (`doc/adr/0007-checklists-are-a-view-over-one-content-model.md`).
///
/// It introduces no node type. A line keeps whatever block it already is —
/// a heading stays a heading, a bulleted line keeps its bullet — and gains a
/// box in front of it, so turning the mode off leaves the note exactly as it
/// was. Two attributes carry the whole of it, both inside the document and
/// therefore inside `content_json`: [checkboxesKey] on the document root says
/// the mode is on, and [checkedKey] on a line says that line is ticked.
/// Nothing crosses the wire that did not before.
///
/// Holds no state and is built per frame from `EditorSession.editorState`,
/// the way `TextMarkup` is, which is what makes it correct when a version
/// arriving from the account replaces that state entirely.
///
/// **Unlike `TextMarkup`, no command here reads the selection to decide
/// what to do.** The mode is a property of the whole document and its
/// commands act on all of it, so there is no caret for one to need and none
/// of them is silent for the want of one. [moveLine] reads it all the same,
/// and for the opposite reason: it carries the caret over a move that
/// renumbers the paths under it.
class ChecklistView {
  const ChecklistView(this.editorState);

  final EditorState editorState;

  /// Set on the document root while the note renders its lines with boxes.
  static const checkboxesKey = 'checkboxes';

  /// Set on a line while it is ticked. Absent rather than false when it is
  /// not, so an untouched note carries no mention of it at all.
  static const checkedKey = 'checked';

  /// Whether the document [node] belongs to is showing its checkboxes.
  ///
  /// Static and read off the node's own root, so a block builder can ask it
  /// without being rebuilt when the mode flips: the root's own change already
  /// rebuilds the page under it.
  static bool showsCheckboxes(Node node) {
    var root = node;
    for (var parent = node.parent; parent != null; parent = parent.parent) {
      root = parent;
    }
    return root.attributes[checkboxesKey] == true;
  }

  /// Whether [line] is ticked.
  static bool isChecked(Node line) => line.attributes[checkedKey] == true;

  bool get isShowing => showsCheckboxes(editorState.document.root);

  bool get hasCheckedItems => lines.any(isChecked);

  /// Every line of the note, in the order it reads, at any depth.
  ///
  /// **A line is a node that carries a delta.** A divider or an image has
  /// none: there is no text on it to tick off, and it gets no box.
  Iterable<Node> get lines => _linesUnder(editorState.document.root);

  /// Turns the mode on. Writes nothing on a note that is already showing.
  Future<void> show() async {
    if (isShowing) return;
    final transaction = editorState.transaction
      ..updateNode(editorState.document.root, {checkboxesKey: true});
    await editorState.apply(transaction);
  }

  /// Turns the mode off, and answers what happens to the ticked lines:
  /// [deleteCheckedItems] removes them, and otherwise they stay as text.
  ///
  /// **Ticks never survive hiding.** Showing the boxes again gives every line
  /// an empty box, which is what Google Keep does.
  ///
  /// One transaction, so one undo puts the whole note back — the boxes, the
  /// ticks and anything the delete took with them.
  Future<void> hide({bool deleteCheckedItems = false}) async {
    if (!isShowing) return;
    final checked = lines.where(isChecked).toList(growable: false);
    final transaction = editorState.transaction
      ..updateNode(editorState.document.root, {checkboxesKey: null});
    if (deleteCheckedItems) {
      _delete(transaction, checked);
    } else {
      _untick(transaction, checked);
    }
    await editorState.apply(transaction);
  }

  /// Clears every tick and leaves the boxes showing.
  Future<void> uncheckAll() async {
    final checked = lines.where(isChecked).toList(growable: false);
    if (checked.isEmpty) return;
    final transaction = editorState.transaction;
    _untick(transaction, checked);
    await editorState.apply(transaction);
  }

  /// Removes every ticked line, and leaves the boxes showing.
  Future<void> deleteCheckedItems() async {
    final checked = lines.where(isChecked).toList(growable: false);
    if (checked.isEmpty) return;
    final transaction = editorState.transaction;
    _delete(transaction, checked);
    await editorState.apply(transaction);
  }

  /// Ticks or unticks one [line].
  ///
  /// The selection is deliberately left where it was: a tap on a box is not a
  /// tap into the text, and moving the caret onto the line would open the
  /// keyboard over a note the user is reading through.
  Future<void> setChecked(Node line, {required bool checked}) async {
    if (isChecked(line) == checked) return;
    final transaction = editorState.transaction
      // Removed rather than stored as false, the rule the delta attributes in
      // `TextMarkup` already follow: an unticked line says nothing about
      // ticking.
      ..updateNode(line, {checkedKey: checked ? true : null});
    await editorState.apply(transaction, withUpdateSelection: false);
  }

  /// Moves [line] to [toIndex] among its own siblings, taking whatever is
  /// nested under it along.
  ///
  /// **[toIndex] counts the siblings the line is not in.** `moveNode` is a
  /// delete followed by an insert, and the transaction transforms the
  /// insertion path against the deletion — so an index taken in the list the
  /// line is still in is one too high on one side of it, and the classic
  /// symptom is a line dragged down by exactly one slot not moving at all.
  /// Counting in the space the line has already left has no such side:
  /// the line ends up at [toIndex], and [toIndex] where it started is
  /// exactly the drop that writes nothing.
  ///
  /// Nothing but the position changes — not the parent, not the depth, not
  /// the block type. Order is node order inside the document, so it
  /// round-trips through `content_json` like any other edit and nothing new
  /// crosses the wire.
  Future<void> moveLine(Node line, int toIndex) async {
    final siblings = line.parent?.children;
    if (siblings == null) return;
    final from = siblings.indexOf(line);
    if (from < 0 || toIndex < 0 || toIndex >= siblings.length) return;
    if (toIndex == from) return;
    final caret = _CaretOnItsLine.of(editorState);
    final path = line.path.parent.child(toIndex > from ? toIndex + 1 : toIndex);
    final transaction = editorState.transaction..moveNode(path, line);
    await editorState.apply(transaction, withUpdateSelection: false);
    caret?.restore(editorState);
  }

  void _untick(Transaction transaction, List<Node> checked) {
    for (final line in checked) {
      transaction.updateNode(line, {checkedKey: null});
    }
  }

  void _delete(Transaction transaction, List<Node> checked) {
    // A note with no line left in it has nowhere for a caret to go, which is
    // the same reason a note that was never written in is opened with one
    // empty paragraph in it. Added before the deletions rather than after, so
    // that it is the same transaction and one undo still takes all of it back.
    if (lines.every(isChecked)) {
      transaction.insertNode([
        editorState.document.root.children.length,
      ], paragraphNode());
    }
    transaction.deleteNodes(checked);
  }

  Iterable<Node> _linesUnder(Node node) sync* {
    for (final child in node.children) {
      if (child.delta != null) yield child;
      yield* _linesUnder(child);
    }
  }
}

/// Where the caret is, held by the lines it is in rather than by their paths.
///
/// A move renumbers every sibling it passes, the moved line included, so a
/// selection kept as a pair of paths comes back pointing at whichever line
/// has since taken that index. The node objects survive it — `moveNode`
/// re-inserts the very node it deleted — so each end is asked for its path
/// again once the move is done.
class _CaretOnItsLine {
  const _CaretOnItsLine(this._selection, this._start, this._end);

  final Selection _selection;
  final Node _start;
  final Node _end;

  /// The caret [editorState] currently has, or null when it has none or when
  /// either end of it is not on a node this document still holds.
  static _CaretOnItsLine? of(EditorState editorState) {
    final selection = editorState.selection;
    if (selection == null) return null;
    final start = editorState.getNodeAtPath(selection.start.path);
    final end = editorState.getNodeAtPath(selection.end.path);
    if (start == null || end == null) return null;
    return _CaretOnItsLine(selection, start, end);
  }

  /// Puts the caret back on the same lines, at the same offsets.
  void restore(EditorState editorState) {
    editorState.selection = Selection(
      start: Position(path: _start.path, offset: _selection.start.offset),
      end: Position(path: _end.path, offset: _selection.end.offset),
    );
  }
}
