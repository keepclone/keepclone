import 'package:appflowy_editor/appflowy_editor.dart';

import '../../core/util/rank_between.dart';
import 'checklist_view.dart';

/// The order a checklist reads in, and the one level of nesting under it —
/// as arithmetic over a list of lines, with no editor beneath it.
///
/// Two attributes carry the whole of it, both inside the document and so
/// inside `content_json` the way [ChecklistView.checkedKey] already is:
/// [ChecklistView.orderKey] is a line's place in the note's own order, and
/// [ChecklistView.indentKey] says the line is nested under the one above it.
/// Nothing crosses the wire that did not before.
///
/// **The view order has to be the document order.** AppFlowy resolves a tap
/// by binary-searching the root's children on the assumption that their
/// rects rise with their index, and its selection service is not something
/// an embedder can replace — so a ticked line sinking below the others is a
/// real move of nodes and not a rendering order over an unchanged document
/// (`frontend/doc/architecture/editor-screen.md`).
///
/// **Nesting is an attribute, not node depth.** A ticked child leaves its
/// parent and lands among the ticked lines, so it cannot be that parent's
/// child in the tree. Which line a nested one belongs to is positional:
/// [parentOf] is the nearest unindented line before it in [canonical] order,
/// so no move has a parent link to maintain.
///
/// It takes an `Iterable<Node>` — the note's own lines, which are the
/// document root's children — rather than an `EditorState`, because
/// everything here has to be checkable without a document under it.
/// [ChecklistView] is what writes any of it.
class ChecklistOrder {
  ChecklistOrder(Iterable<Node> lines) : _lines = List.of(lines) {
    for (var index = 0; index < _lines.length; index++) {
      _read[_lines[index]] = index;
    }
    _mintTheRanksThatAreMissing();
  }

  /// The lines, in the order the document holds them.
  final List<Node> _lines;

  /// Where each line reads in the document, which is what breaks a tie
  /// between two lines carrying the same rank — a pair only a fork can
  /// produce, and `List.sort` is not stable.
  final Map<Node, int> _read = Map<Node, int>.identity();

  final Map<Node, String> _rank = Map<Node, String>.identity();
  final Map<Node, String> _owed = Map<Node, String>.identity();

  /// The note's own order, ticked or not: every line by its rank.
  ///
  /// This is where a nested line finds its parent and a ticked one finds the
  /// place it goes back to, so it is deliberately *not* the order the
  /// document reads in — [sorted] is.
  late final List<Node> canonical = _lines.toList()..sort(_byRank);

  /// The lines the note shows above the ticked ones, in the order they read.
  late final List<Node> unticked = [
    for (final line in canonical)
      if (!ChecklistView.isChecked(line)) line,
  ];

  /// The ticked lines, in the order they read inside the checked section.
  late final List<Node> ticked = [
    for (final line in canonical)
      if (ChecklistView.isChecked(line)) line,
  ];

  /// The order the document is kept in: the unticked lines, then the ticked
  /// ones, each run in [canonical] order.
  late final List<Node> sorted = [...unticked, ...ticked];

  /// Whether the document already reads in [sorted] order.
  bool get isSorted {
    for (var index = 0; index < _lines.length; index++) {
      if (!identical(_lines[index], sorted[index])) return false;
    }
    return true;
  }

  /// The rank of [line]: the one it carries, or the one it is owed.
  ///
  /// Throws [ArgumentError] when [line] is not one of the lines this order
  /// was built over. Answering anyway would be a rank nothing else in the
  /// note was placed against.
  String rankOf(Node line) {
    final rank = _rank[line];
    if (rank == null) {
      throw ArgumentError.value(line, 'line', 'not a line of this note');
    }
    return rank;
  }

  /// Every line carrying no usable rank, with the rank to give it.
  ///
  /// Ranks are minted lazily and never eagerly: until something is ticked
  /// the document order *is* the note's order, so a note nobody has ticked a
  /// line in carries no ranks at all. The first command that has to sort
  /// writes these, in the transaction that caused it.
  Map<Node, String> get ranksOwed => Map.unmodifiable(_owed);

  /// The order the document reads in once [isTicked] is what is ticked.
  ///
  /// A command builds its transaction against a document it has not changed
  /// yet, so the tick it is about to write is a prediction rather than
  /// something [sorted] could read off the nodes.
  List<Node> sortedIf(bool Function(Node line) isTicked) => [
    for (final line in canonical)
      if (!isTicked(line)) line,
    for (final line in canonical)
      if (isTicked(line)) line,
  ];

  /// [line] and every line nested under it, in [canonical] order.
  ///
  /// What a tick carries with it: checking a parent checks its children, and
  /// unchecking it unchecks them, wherever they have got to. A nested line
  /// carries nothing — one level is all there is.
  List<Node> groupOf(Node line) {
    if (isIndented(line)) return [line];
    final at = _placeIn(canonical, line);
    if (at < 0) return [line];
    final group = [line];
    for (var index = at + 1; index < canonical.length; index++) {
      if (!isIndented(canonical[index])) break;
      group.add(canonical[index]);
    }
    return group;
  }

  /// The line [line] is nested under, or null when it is not nested or has
  /// nothing above it to belong to.
  Node? parentOf(Node line) {
    if (!isIndented(line)) return null;
    for (var index = _placeIn(canonical, line) - 1; index >= 0; index--) {
      if (!isIndented(canonical[index])) return canonical[index];
    }
    return null;
  }

  /// The lines nested under nothing, which no command may leave behind.
  ///
  /// The one repair positional parentage needs: deleting the ticked lines,
  /// or dragging a nested line to the top of the note, can leave a line
  /// indented with no parent for it to belong to.
  List<Node> get orphans => orphansIn(canonical);

  /// The lines of [reading] that are nested under nothing, [reading] being
  /// lines in the order they are meant to be read in.
  static List<Node> orphansIn(List<Node> reading) {
    final orphans = <Node>[];
    var hasSomethingToBelongTo = false;
    for (final line in reading) {
      if (!isIndented(line)) {
        hasSomethingToBelongTo = true;
      } else if (!hasSomethingToBelongTo) {
        orphans.add(line);
      }
    }
    return orphans;
  }

  /// The level the head of [unit] takes once [unit] stands in [reading].
  ///
  /// **The position decides the level.** The head is nested when the line
  /// immediately below the whole run is nested, and flat otherwise — the
  /// end of the run included, so a line dropped at the bottom of the note
  /// lands flat. Below the *run* and not below the head, because a family's
  /// own children sit under it and a head reading its first child would
  /// nest itself.
  ///
  /// A unit carrying children takes no level at all. One level is all there
  /// is, so a family that nested would leave its children at two; the slots
  /// a family is offered already keep it out of another family's middle
  /// ([unitsFor]), and this is the same rule where a note arrived holding a
  /// nested line with nothing above it.
  ///
  /// [reading] is the order the lines are meant to be read in once the drop
  /// has landed, not the one the document still holds.
  static int indentAfterDrop(List<Node> reading, List<Node> unit) {
    if (unit.length > 1) return 0;
    final below = _placeIn(reading, unit.last) + 1;
    if (below <= 0 || below >= reading.length) return 0;
    return isIndented(reading[below]) ? 1 : 0;
  }

  /// Whether [line] may take one level of nesting.
  ///
  /// One level is all there is, so a line already nested may not, and a line
  /// with lines nested under it may not — they would end up at two. Nor may
  /// a line with no unindented line above it in the run it reads in: there
  /// would be nothing for it to be nested under.
  bool canIndent(Node line) {
    if (isIndented(line) || ChecklistView.isChecked(line)) return false;
    if (groupOf(line).length > 1) return false;
    for (var index = _placeIn(unticked, line) - 1; index >= 0; index--) {
      if (!isIndented(unticked[index])) return true;
    }
    return false;
  }

  /// Whether [line] may give up the level it has.
  bool canOutdent(Node line) =>
      isIndented(line) && !ChecklistView.isChecked(line);

  /// The units a drag of [line] moves among, in the order they read.
  ///
  /// Which units there are is a question about what is being dragged,
  /// because a drop now decides a level and one level is all there is:
  ///
  /// - **a line heading no family aims at every gap**, the gaps inside a
  ///   family included, so every line is a unit of its own. That is a
  ///   nested line, and equally an unindented one with nothing under it:
  ///   either can be dropped into a family and come out nested.
  /// - **a line heading one aims at the gaps between families**, so the
  ///   families group and the dragged one carries its children along.
  ///   Landing inside another family would put its children at two levels,
  ///   and there is no room for that.
  ///
  /// "Heads a family" is read in the [unticked] run and not in [canonical]:
  /// that is where the drag lives, and a parent whose only child is ticked
  /// has no family left in it to carry.
  ///
  /// Confined to the unticked run: a ticked line carries no handle, and a
  /// drop may not cross into the ticked ones, whose order is the note's own
  /// to decide. Empty when [line] is not one of them.
  List<List<Node>> unitsFor(Node line) {
    final at = _placeIn(unticked, line);
    if (at < 0) return const [];
    if (!_headsAFamily(at)) {
      return [
        for (final other in unticked) [other],
      ];
    }
    final units = <List<Node>>[];
    for (final other in unticked) {
      if (isIndented(other) && units.isNotEmpty) {
        units.last.add(other);
      } else {
        units.add([other]);
      }
    }
    return units;
  }

  /// Whether the unticked line at [at] has a run of lines nested under it.
  bool _headsAFamily(int at) =>
      !isIndented(unticked[at]) &&
      at + 1 < unticked.length &&
      isIndented(unticked[at + 1]);

  /// Whether the checked section's header stands above [line].
  bool headsTheCheckedSection(Node line) =>
      ChecklistView.isChecked(line) && _tickedAbove(line) == null;

  /// The parent the note has to draw above [line] inside the checked
  /// section, or null when it does not have to draw one.
  ///
  /// A ticked child sinks and leaves its parent standing in the unticked
  /// list, so the section would otherwise show a line nested under nothing.
  /// The copy is drawn once per parent: a second ticked child of the same
  /// parent reads under the copy already standing above the first, and a
  /// child whose parent is ticked too has the real thing above it.
  Node? drawnParentFor(Node line) {
    if (!ChecklistView.isChecked(line) || !isIndented(line)) return null;
    final parent = parentOf(line);
    if (parent == null) return null;
    final above = _tickedAbove(line);
    if (above == null) return parent;
    if (identical(above, parent)) return null;
    if (identical(parentOf(above), parent)) return null;
    return parent;
  }

  /// Whether [line] is nested under the line above it.
  static bool isIndented(Node line) =>
      line.attributes[ChecklistView.indentKey] == 1;

  /// The ticked line the document holds before [line], or null when [line]
  /// is the first of them.
  Node? _tickedAbove(Node line) {
    for (var index = _placeIn(_lines, line) - 1; index >= 0; index--) {
      if (ChecklistView.isChecked(_lines[index])) return _lines[index];
    }
    return null;
  }

  int _byRank(Node a, Node b) {
    final byRank = rankOf(a).compareTo(rankOf(b));
    if (byRank != 0) return byRank;
    return (_read[a] ?? 0).compareTo(_read[b] ?? 0);
  }

  /// Gives every rankless line the rank it reads at.
  ///
  /// **The bound after a line is not the rank of the line after it.** Once
  /// something has been ticked, the document order is not the note's own
  /// order any more — a line typed at the end of the unticked run has a
  /// ticked line after it in the document whose rank may be far lower, and
  /// `rankBetween` answers a pair given the wrong way round with a value
  /// that is not between them at all. So the bound above is the smallest
  /// rank in the note that is genuinely above the one below.
  ///
  /// A run of rankless lines is minted left to right, each becoming the
  /// next one's lower bound, so lines typed one after another keep the order
  /// they were typed in.
  void _mintTheRanksThatAreMissing() {
    final taken = <String>[];
    for (final line in _lines) {
      final stored = _storedRank(line);
      if (stored != null) taken.add(stored);
    }
    taken.sort();
    String? below;
    for (final line in _lines) {
      final stored = _storedRank(line);
      if (stored != null) {
        _rank[line] = stored;
        below = stored;
        continue;
      }
      final minted = rankBetween(below, _smallestAbove(taken, below));
      _rank[line] = minted;
      _owed[line] = minted;
      var place = 0;
      while (place < taken.length && taken[place].compareTo(minted) < 0) {
        place++;
      }
      taken.insert(place, minted);
      below = minted;
    }
  }

  /// The smallest rank in [taken] strictly above [below], [taken] being
  /// sorted.
  static String? _smallestAbove(List<String> taken, String? below) {
    for (final rank in taken) {
      if (below == null || rank.compareTo(below) > 0) return rank;
    }
    return null;
  }

  /// The rank [line] carries, or null when it carries none this ordering can
  /// use.
  ///
  /// A rank only ever gets into a document from `rankBetween`, but a
  /// document arrives from another device and another version of this app —
  /// so a value that function would refuse is read as no rank at all and the
  /// line is given a fresh one. Refusing to sort the note is not an answer.
  static String? _storedRank(Node line) {
    final stored = line.attributes[ChecklistView.orderKey];
    if (stored is! String || stored.isEmpty) return null;
    for (final character in stored.codeUnits) {
      if (character < startAlphabet || character > endAlphabet) return null;
    }
    if (stored.codeUnits.last == startAlphabet) return null;
    return stored;
  }

  /// Where [line] sits in [among], by identity — a `Node` carries no
  /// equality of its own, and two lines holding the same words are still two
  /// lines.
  static int _placeIn(List<Node> among, Node line) =>
      among.indexWhere((other) => identical(other, line));
}
