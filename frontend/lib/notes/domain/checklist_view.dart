import 'package:appflowy_editor/appflowy_editor.dart';

/// Checkboxes as a rendering mode over one note, and the four commands that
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
/// **Unlike `TextMarkup`, none of this reads the selection.** The mode is a
/// property of the whole document and the four commands act on all of it, so
/// there is no caret for a command to need and none of them is silent for the
/// want of one.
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
