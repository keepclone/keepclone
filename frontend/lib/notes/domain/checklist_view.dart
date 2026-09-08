import 'package:appflowy_editor/appflowy_editor.dart';

import '../../core/util/rank_between.dart';
import 'checklist_order.dart';

/// Checkboxes as a rendering mode over one note, and the commands that
/// change it (`doc/adr/0007-checklists-are-a-view.md`).
///
/// It introduces no node type. A line keeps whatever block it already is —
/// a heading stays a heading, a bulleted line keeps its bullet — and gains a
/// box in front of it, so turning the mode off leaves the note's text and
/// formatting exactly as they were. Four attributes carry the whole of it,
/// all inside the document and therefore inside `content_json`:
/// [checkboxesKey] on the document root says the mode is on, [checkedKey] on
/// a line says that line is ticked, [indentKey] says it is nested one level
/// under the line above, and [orderKey] is its place in the note's own
/// order. Nothing crosses the wire that did not before.
///
/// **A ticked line sinks.** The document is kept sorted by unticked before
/// ticked and each run in the note's own order, because the editor's caret
/// resolves a tap against the document order and a rendering order over an
/// unchanged document would put the caret in the wrong line
/// (`checklist_order.dart`). Every command that changes what is ticked moves
/// the lines in the same transaction that changed it, so one undo takes the
/// tick and the move back together.
///
/// Holds no state and is built per frame from `EditorSession.editorState`,
/// the way `TextMarkup` is, which is what makes it correct when a version
/// arriving from the account replaces that state entirely.
///
/// **Unlike `TextMarkup`, no command here reads the selection to decide
/// what to do.** The mode is a property of the whole document and its
/// commands act on all of it, so there is no caret for one to need and none
/// of them is silent for the want of one. What they do with it is the
/// opposite: a move renumbers the paths under the caret and has to come out
/// on the line it went in on, and the two commands that add and take a line
/// away put the caret where the reader is next going to type.
class ChecklistView {
  const ChecklistView(this.editorState);

  final EditorState editorState;

  /// Set on the document root while the note renders its lines with boxes.
  static const checkboxesKey = 'checkboxes';

  /// Set on a line while it is ticked. Absent rather than false when it is
  /// not, so an untouched note carries no mention of it at all.
  static const checkedKey = 'checked';

  /// Set to 1 on a line nested under the line above it. One level is all
  /// there is, and the key is absent at level zero.
  static const indentKey = 'indent';

  /// A line's place in the note's own order, as a rank string minted by
  /// `rankBetween` — the ordering the notes list already runs on.
  ///
  /// Absent until the note needs one: while nothing has been ticked, the
  /// document order *is* the note's order (`checklist_order.dart`).
  static const orderKey = 'order';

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
  ///
  /// One attribute and no ranks: until a line is ticked there is nothing the
  /// document order fails to say.
  Future<void> show() async {
    if (isShowing) return;
    final transaction = editorState.transaction
      ..updateNode(editorState.document.root, {checkboxesKey: true});
    await editorState.apply(transaction);
  }

  /// Turns the mode off, and answers what happens to the ticked lines:
  /// [deleteCheckedItems] removes them, and otherwise they stay as text.
  ///
  /// **Nothing about the mode survives hiding** — not the ticks, not the
  /// nesting, not the order. Showing the boxes again gives every line an
  /// empty box at level zero, which is what Google Keep does.
  ///
  /// **Every line stays where it stands.** Hiding drops the order rather
  /// than replaying it: the note reads in the order the reader last saw it
  /// in, sinking and all.
  ///
  /// One transaction, so one undo puts the whole note back — the boxes, the
  /// ticks, the nesting and anything the delete took with them.
  Future<void> hide({bool deleteCheckedItems = false}) async {
    if (!isShowing) return;
    final checked = lines.where(isChecked).toList(growable: false);
    final transaction = editorState.transaction
      ..updateNode(editorState.document.root, {checkboxesKey: null});
    for (final line in _noteLines) {
      if (deleteCheckedItems && isChecked(line)) continue;
      _write(transaction, line, {indentKey: null, orderKey: null});
    }
    if (deleteCheckedItems) {
      // The one caller that keeps the guard: it turns the mode off in the
      // same transaction, so a note left with no line here would have no row
      // to add one from and no way to type.
      _delete(transaction, checked, showingAfterwards: false);
    } else {
      _untick(transaction, checked);
    }
    await editorState.apply(transaction);
  }

  /// Clears every tick and leaves the boxes showing.
  ///
  /// Every line goes back to the place the note's own order gives it, which
  /// is what a note with nothing ticked reads in.
  Future<void> uncheckAll() async {
    final checked = lines.where(isChecked).toList(growable: false);
    if (checked.isEmpty) return;
    final order = _order;
    final transaction = editorState.transaction;
    _untick(transaction, checked);
    _mintRanks(transaction, order);
    _sortInto(transaction, _noteLines, order.canonical);
    await _applyKeepingTheCaret(transaction);
  }

  /// Removes every ticked line, and leaves the boxes showing.
  ///
  /// It may empty the note, because the note is still showing its boxes
  /// afterwards and the row that adds a line is on screen — see [_delete].
  Future<void> deleteCheckedItems() async {
    final checked = lines.where(isChecked).toList(growable: false);
    if (checked.isEmpty) return;
    final surviving = [
      for (final line in _noteLines)
        if (!isChecked(line)) line,
    ];
    final left = ChecklistOrder(surviving);
    final transaction = editorState.transaction;
    _outdent(transaction, left.orphans);
    _delete(transaction, checked, showingAfterwards: true);
    _sortInto(transaction, surviving, left.canonical);
    await editorState.apply(transaction);
  }

  /// Removes [line] and every line nested under it.
  ///
  /// **A clear takes what a tick carries** — [ChecklistOrder.groupOf], the
  /// line and its children wherever a tick has moved them to, so a child
  /// that sank into the checked section goes with its parent. A nested line
  /// clears alone; one level is all there is. No line is left nested under
  /// nothing, and it is all one transaction, so one undo puts the family
  /// back whole.
  ///
  /// The caret lands at the start of the line the group read before, or at
  /// the end of the line before it where the group was last, so clearing
  /// several items is a run of taps with the keyboard up. A note cleared to
  /// nothing keeps no line and no caret: the row that adds one is what is
  /// left on screen ([addItem]).
  Future<void> clear(Node line) async {
    if (!isShowing || !_isNoteLine(line)) return;
    final order = _order;
    final group = order.groupOf(line);
    final gone = Set<Node>.identity()..addAll(group);
    final surviving = [
      for (final other in _noteLines)
        if (!gone.contains(other)) other,
    ];
    final left = ChecklistOrder(surviving);
    final landing = _whereTheCaretLands(order, group);
    final transaction = editorState.transaction;
    _outdent(transaction, left.orphans);
    _delete(transaction, group, showingAfterwards: true);
    _sortInto(transaction, surviving, left.sorted);
    await editorState.apply(transaction, withUpdateSelection: false);
    _putTheCaretOn(landing);
  }

  /// Appends an empty unticked line at the end of the unticked run, and puts
  /// the caret in it.
  ///
  /// What the note's own `+ List item` row does
  /// (`presentation/note_editor/widgets/drawn_rows.dart`), and the only way
  /// back into a note that has been cleared to nothing.
  ///
  /// **It writes no rank.** The line is inserted where it reads — after the
  /// last unticked line the document holds — and [ChecklistOrder] mints
  /// exactly that rank for it the moment something has to sort. Writing one
  /// here would give a note nobody has ticked a line in its first `order`
  /// attribute, and ranks in this feature are minted lazily and never
  /// eagerly (`checklist_order.dart`).
  Future<void> addItem() async {
    if (!isShowing) return;
    final line = _anEmptyLine();
    final at = _noteLines.lastIndexWhere((other) => !isChecked(other)) + 1;
    final transaction = editorState.transaction
      // The node itself and not a copy of it, so the caret can be placed on
      // it once the transaction has landed.
      ..insertNode([at], line, deepCopy: false);
    await editorState.apply(transaction, withUpdateSelection: false);
    _putTheCaretOn((line: line, offset: 0));
  }

  /// Ticks or unticks one [line], and every line nested under it.
  ///
  /// The tick and the move it causes are one transaction, so one undo takes
  /// both back. The caret keeps the line it was on rather than the path,
  /// and is otherwise left where it was: a tap on a box is not a tap into
  /// the text, and moving the caret onto the line would open the keyboard
  /// over a note the user is reading through.
  Future<void> setChecked(Node line, {required bool checked}) async {
    if (!_isNoteLine(line)) return _tickInPlace(line, checked: checked);
    final order = _order;
    final group = order.groupOf(line);
    // Not a comparison of [line] alone: a parent whose child was unticked on
    // its own is ticked already and still has a child to carry with it.
    if (group.every((node) => isChecked(node) == checked)) return;
    final afterwards = Set<Node>.identity()
      ..addAll(_noteLines.where(isChecked));
    if (checked) {
      afterwards.addAll(group);
    } else {
      afterwards.removeAll(group);
    }
    final transaction = editorState.transaction;
    for (final node in group) {
      // Removed rather than stored as false, the rule the delta attributes
      // in `TextMarkup` already follow: an unticked line says nothing about
      // ticking.
      _write(transaction, node, {checkedKey: checked ? true : null});
    }
    _mintRanks(transaction, order);
    _sortInto(transaction, _noteLines, order.sortedIf(afterwards.contains));
    await _applyKeepingTheCaret(transaction);
  }

  /// Nests [line] one level under the line above it, or takes that level
  /// away.
  ///
  /// Writes nothing where the level would not change, and nothing at all
  /// where [ChecklistOrder] refuses it — a line already nested cannot go
  /// deeper, a line with lines under it cannot go in at all, and the first
  /// line of the note has nothing to be nested under.
  Future<void> setIndent(Node line, {required int indent}) async {
    if (!_isNoteLine(line)) return;
    final order = _order;
    if (indent == 1 && !order.canIndent(line)) return;
    if (indent == 0 && !order.canOutdent(line)) return;
    final transaction = editorState.transaction;
    _write(transaction, line, {indentKey: indent == 1 ? 1 : null});
    await _apply(transaction);
  }

  /// Whether [line] may take a level of nesting, or give the one it has up.
  bool canIndent(Node line) =>
      isShowing && _isNoteLine(line) && _order.canIndent(line);

  bool canOutdent(Node line) =>
      isShowing && _isNoteLine(line) && _order.canOutdent(line);

  /// The units a drag of [line] moves it among, in the order they read.
  ///
  /// A line of a note showing its boxes moves among the unticked families —
  /// see [ChecklistOrder.unitsFor]. Anything else, a line nested under
  /// another node or a note with no boxes on it, moves among its own
  /// siblings one at a time, which is all order meant before there was a
  /// checklist order.
  List<List<Node>> dragUnitsFor(Node line) {
    if (isShowing && _isNoteLine(line)) return _order.unitsFor(line);
    final siblings = line.parent?.children;
    if (siblings == null) return const [];
    return [
      for (final sibling in siblings) [sibling],
    ];
  }

  /// Moves the unit [line] heads to [toIndex] among the units it is not in
  /// (`dragUnitsFor`).
  ///
  /// **[toIndex] counts the units the line is not in.** `moveNode` is a
  /// delete followed by an insert, and the transaction transforms the
  /// insertion path against the deletion — so an index taken in the list the
  /// line is still in is one too high on one side of it, and the classic
  /// symptom is a line dragged down by exactly one slot not moving at all.
  /// Counting in the space the line has already left has no such side: the
  /// unit ends up at [toIndex], and [toIndex] where it started is exactly
  /// the drop that writes nothing.
  ///
  /// **The place the drop lands in decides the level it lands at.** The
  /// moved run's head takes the level of the line immediately below the run
  /// once it stands there, so a line dropped into a family joins it and one
  /// dropped past the end of a family's scope comes out flat
  /// ([ChecklistOrder.indentAfterDrop]). A drop back into the slot the line
  /// came from writes nothing at all — not the order, and not the level,
  /// which is why a level the sideways drag put on a line survives a drag
  /// that changes nothing.
  ///
  /// The moved lines take fresh ranks between the units either side of them,
  /// and a nested line dropped where there is nothing above it to belong to
  /// is outdented — all in the one transaction the move is. The repair comes
  /// after the rule and so has the last word, which is what keeps a note
  /// that arrived holding an orphan from being handed one back.
  Future<void> moveLine(Node line, int toIndex) async {
    if (!isShowing || !_isNoteLine(line)) {
      return _moveAmongSiblings(line, toIndex);
    }
    final order = _order;
    final units = order.unitsFor(line);
    final from = units.indexWhere((unit) => identical(unit.first, line));
    if (from < 0 || toIndex < 0 || toIndex >= units.length) return;
    if (toIndex == from) return;
    final unit = units[from];
    final rest = [...units]..removeAt(from);
    final placed = [
      for (final other in [...rest]..insert(toIndex, unit)) ...other,
    ];
    final transaction = editorState.transaction;
    _mintRanks(transaction, order);
    _rerank(transaction, unit, order: order, rest: rest, toIndex: toIndex);
    _indent(transaction, line, ChecklistOrder.indentAfterDrop(placed, unit));
    _outdent(transaction, ChecklistOrder.orphansIn(placed));
    _sortInto(transaction, _noteLines, [...placed, ...order.ticked]);
    await _applyKeepingTheCaret(transaction);
  }

  /// The note's own lines: the document root's children, which are the only
  /// ones an order and a level of nesting are about.
  List<Node> get _noteLines => editorState.document.root.children;

  ChecklistOrder get _order => ChecklistOrder(_noteLines);

  bool _isNoteLine(Node line) =>
      identical(line.parent, editorState.document.root);

  /// Ticks a line the note's order has nothing to say about.
  ///
  /// A line nested under another node cannot sink: it would have to leave
  /// its parent, and depth is not what this feature nests with. It is struck
  /// and dimmed where it stands.
  Future<void> _tickInPlace(Node line, {required bool checked}) async {
    if (isChecked(line) == checked) return;
    final transaction = editorState.transaction
      ..updateNode(line, {checkedKey: checked ? true : null});
    await editorState.apply(transaction, withUpdateSelection: false);
  }

  /// The move a note with no order to it makes: one line among its own
  /// siblings, taking whatever is nested under it along.
  Future<void> _moveAmongSiblings(Node line, int toIndex) async {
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

  /// The ranks the lines of [unit] take once it sits at [toIndex] among
  /// [rest].
  ///
  /// One rank each, in order, so the unit stays one run wherever it lands:
  /// the head goes between the units either side of it, and each line under
  /// it goes between the line before it and that same upper bound.
  void _rerank(
    Transaction transaction,
    List<Node> unit, {
    required ChecklistOrder order,
    required List<List<Node>> rest,
    required int toIndex,
  }) {
    final below = toIndex == 0 ? null : order.rankOf(rest[toIndex - 1].last);
    final above = toIndex == rest.length
        ? null
        : order.rankOf(rest[toIndex].first);
    var previous = below;
    for (final line in unit) {
      previous = rankBetween(previous, above);
      _write(transaction, line, {orderKey: previous});
    }
  }

  void _untick(Transaction transaction, List<Node> checked) {
    for (final line in checked) {
      transaction.updateNode(line, {checkedKey: null});
    }
  }

  void _indent(Transaction transaction, Node line, int indent) {
    _write(transaction, line, {indentKey: indent == 1 ? 1 : null});
  }

  void _outdent(Transaction transaction, List<Node> lines) {
    for (final line in lines) {
      _write(transaction, line, {indentKey: null});
    }
  }

  void _mintRanks(Transaction transaction, ChecklistOrder order) {
    for (final entry in order.ranksOwed.entries) {
      _write(transaction, entry.key, {orderKey: entry.value});
    }
  }

  /// Deletes [removed], and keeps the note from being left with nowhere to
  /// type.
  ///
  /// **A note keeps at least one line unless it is showing its checkboxes.**
  /// With the boxes on there is somewhere to type from without one — the
  /// `+ List item` row stands whether the note holds a line or not — so a
  /// note cleared to nothing is a legal state and neither [clear] nor
  /// [deleteCheckedItems] guards against it. With the boxes off there is no
  /// such row and a note with no line has nowhere for a caret to go, which
  /// is the same reason a note that was never written in is opened with one
  /// empty paragraph: [hide] is the one caller that passes false.
  ///
  /// The line goes in before the deletions rather than after, so that it is
  /// the same transaction and one undo still takes all of it back.
  void _delete(
    Transaction transaction,
    List<Node> removed, {
    required bool showingAfterwards,
  }) {
    if (!showingAfterwards && removed.length == lines.length) {
      transaction.insertNode([
        editorState.document.root.children.length,
      ], _anEmptyLine());
    }
    transaction.deleteNodes(removed);
  }

  /// The empty line this feature puts into a note: the one the row adds, and
  /// the one a delete leaves behind where the note would otherwise have
  /// nowhere to type.
  static Node _anEmptyLine() => paragraphNode();

  /// Where the caret goes once [group] is cleared: the start of the line the
  /// group read before in the note's own order, the end of the line before
  /// it where the group was last, and nowhere at all when the note keeps no
  /// line.
  ///
  /// The line rather than its path, for the reason [_CaretOnItsLine] holds
  /// nodes: a deletion renumbers everything after it, so the landing line is
  /// asked for its path again once the transaction has landed.
  ({Node line, int offset})? _whereTheCaretLands(
    ChecklistOrder order,
    List<Node> group,
  ) {
    final canonical = order.canonical;
    final at = canonical.indexWhere((line) => identical(line, group.first));
    if (at < 0) return null;
    // The group is a run of [canonical], so the line after it is the one the
    // whole family read before.
    final after = at + group.length;
    if (after < canonical.length) return (line: canonical[after], offset: 0);
    if (at == 0) return null;
    final before = canonical[at - 1];
    return (line: before, offset: before.delta?.length ?? 0);
  }

  /// Puts the caret at [landing], and takes it off the note entirely where
  /// there is nowhere for it to go — no line left, or a line the transaction
  /// turned out to delete. A stale selection into a deleted path is worse
  /// than none.
  void _putTheCaretOn(({Node line, int offset})? landing) {
    if (landing == null || landing.line.parent == null) {
      editorState.selection = null;
      return;
    }
    editorState.selection = Selection.collapsed(
      Position(path: landing.line.path, offset: landing.offset),
    );
  }

  /// Writes [attributes] on [node], and nothing where they change nothing.
  ///
  /// An operation whose attributes match what the node already carries is
  /// dropped when the transaction is applied but not when it is built, so a
  /// command that wrote them anyway would leave a non-empty transaction
  /// behind and queue a snapshot of an unchanged note.
  void _write(Transaction transaction, Node node, Attributes attributes) {
    final changed = <String, Object?>{
      for (final entry in attributes.entries)
        if (node.attributes[entry.key] != entry.value) entry.key: entry.value,
    };
    if (changed.isEmpty) return;
    transaction.updateNode(node, changed);
  }

  /// Puts the note's lines into [target] order, moving as few of them as it
  /// can.
  ///
  /// Whatever already reads in the target order stays where it is; every
  /// other line is taken out and put back where it belongs. The lines left
  /// alone are a common subsequence of the two orders by construction, which
  /// is what makes the list this walks alongside the transaction correct.
  ///
  /// **The insertions are added untransformed, and they go last.**
  /// `Transaction.add` reads a path in the document as it stood before the
  /// transaction and forwards it through every operation already in it — and
  /// a position that only exists *after* those operations cannot be written
  /// in that space at all. Deletions have no such problem, because
  /// `deleteNode` takes the node's own path and the transaction forwards it;
  /// so they go through the ordinary door, and only the insertions are
  /// placed by hand, in the evolving list.
  void _sortInto(
    Transaction transaction,
    List<Node> current,
    List<Node> target,
  ) {
    final place = Map<Node, int>.identity();
    for (var index = 0; index < target.length; index++) {
      place[target[index]] = index;
    }
    final staying = Set<Node>.identity();
    var reached = 0;
    for (final line in target) {
      final at = current.indexOf(line, reached);
      if (at < 0) continue;
      staying.add(line);
      reached = at + 1;
    }
    if (staying.length == current.length) return;
    final moving = [
      for (final line in target)
        if (!staying.contains(line)) line,
    ];
    for (final line in moving) {
      transaction.deleteNode(line);
    }
    final settled = [
      for (final line in current)
        if (staying.contains(line)) line,
    ];
    for (final line in moving) {
      var to = 0;
      while (to < settled.length && place[settled[to]]! < place[line]!) {
        to++;
      }
      transaction.add(InsertOperation([to], [line]), transform: false);
      settled.insert(to, line);
    }
  }

  /// Applies [transaction], or drops it when it would change nothing.
  Future<void> _apply(Transaction transaction) async {
    if (transaction.operations.isEmpty) return;
    await editorState.apply(transaction, withUpdateSelection: false);
  }

  /// Applies [transaction] and puts the caret back on the line it was on.
  Future<void> _applyKeepingTheCaret(Transaction transaction) async {
    if (transaction.operations.isEmpty) return;
    final caret = _CaretOnItsLine.of(editorState);
    await editorState.apply(transaction, withUpdateSelection: false);
    caret?.restore(editorState);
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
/// has since taken that index. The node objects survive it — a move is a
/// delete and an insert of the very same node — so each end is asked for its
/// path again once the move is done.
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
  ///
  /// A line the command deleted has no path to go back to, and the caret is
  /// left wherever the deletion put it.
  void restore(EditorState editorState) {
    if (_start.parent == null || _end.parent == null) return;
    editorState.selection = Selection(
      start: Position(path: _start.path, offset: _selection.start.offset),
      end: Position(path: _end.path, offset: _selection.end.offset),
    );
  }
}
