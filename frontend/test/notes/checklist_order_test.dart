import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/util/rank_between.dart';
import 'package:keepclone/notes/domain/checklist_order.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';

/// The order a checklist reads in, over a list of lines and nothing else:
/// no editor, no document, no screen. This is where the feature can be
/// wrong in ways a widget test would only ever show as a smudge.
void main() {
  Node line(
    String text, {
    bool checked = false,
    bool indented = false,
    String? rank,
  }) => paragraphNode(
    text: text,
    attributes: {
      if (checked) ChecklistView.checkedKey: true,
      if (indented) ChecklistView.indentKey: 1,
      if (rank != null) ChecklistView.orderKey: rank,
    },
  );

  /// The lines by their words, which is what a test can read.
  List<String> words(List<Node> lines) => [
    for (final node in lines) node.delta!.toPlainText(),
  ];

  /// [lines], attached to a document, because a line's place among its
  /// siblings is something it asks its parent for.
  List<Node> noteOf(List<Node> lines) {
    final document = Document.blank()..insert([0], lines);
    return document.root.children;
  }

  ChecklistOrder orderOf(List<Node> lines) => ChecklistOrder(noteOf(lines));

  group('what the note reads in', () {
    test('unticked lines read before ticked ones', () {
      final order = orderOf([
        line('milk', rank: 'b'),
        line('bread', checked: true, rank: 'c'),
        line('jam', rank: 'd'),
      ]);

      check(words(order.sorted)).deepEquals(['milk', 'jam', 'bread']);
    });

    test('and each run reads in the note\'s own order', () {
      final order = orderOf([
        line('jam', checked: true, rank: 'x'),
        line('bread', checked: true, rank: 'c'),
        line('milk', rank: 'd'),
        line('eggs', rank: 'b'),
      ]);

      check(words(order.sorted)) //
          .deepEquals(['eggs', 'milk', 'bread', 'jam']);
    });

    test('the note\'s own order keeps the ticked lines in their places', () {
      final order = orderOf([
        line('milk', rank: 'b'),
        line('jam', rank: 'd'),
        line('bread', checked: true, rank: 'c'),
      ]);

      check(words(order.canonical)).deepEquals(['milk', 'bread', 'jam']);
    });

    test('a document already in that order says so', () {
      final order = orderOf([
        line('milk', rank: 'b'),
        line('bread', checked: true, rank: 'c'),
      ]);

      check(order.isSorted).isTrue();
    });

    test('and one that is not says so too', () {
      final order = orderOf([
        line('bread', checked: true, rank: 'c'),
        line('milk', rank: 'b'),
      ]);

      check(order.isSorted).isFalse();
    });

    test('two lines that a fork gave one rank keep the note\'s order', () {
      // `List.sort` is not stable, so the tie has to be broken by something.
      final order = orderOf([
        line('milk', rank: 'c'),
        line('bread', rank: 'c'),
      ]);

      check(words(order.canonical)).deepEquals(['milk', 'bread']);
    });
  });

  group('the ranks a note is owed', () {
    test('a note nobody has ticked a line in reads as it was typed', () {
      final order = orderOf([line('milk'), line('bread'), line('jam')]);

      check(words(order.canonical)).deepEquals(['milk', 'bread', 'jam']);
    });

    test('and a run of new lines keeps the order it was typed in', () {
      final order = orderOf([
        line('milk', rank: 'b'),
        line('bread'),
        line('jam'),
        line('eggs', rank: 'x'),
      ]);

      check(order.ranksOwed).length.equals(2);
      check(words(order.canonical)) //
          .deepEquals(['milk', 'bread', 'jam', 'eggs']);
    });

    test('a line typed above everything lands above everything', () {
      final order = orderOf([line('milk'), line('bread', rank: 'n')]);

      check(words(order.canonical)).deepEquals(['milk', 'bread']);
    });

    test('a new line reads after the sunk line it was typed above', () {
      // The bound above a rankless line is not the rank of the line after
      // it: `jam` sank, and its rank is *below* the line the new one was
      // typed after.
      final order = orderOf([
        line('milk', rank: 'n'),
        line('bread'),
        line('jam', checked: true, rank: 'g'),
      ]);

      check(words(order.canonical)).deepEquals(['jam', 'milk', 'bread']);
      check(words(order.sorted)).deepEquals(['milk', 'bread', 'jam']);
    });

    test('a rank no ordering could have written is minted afresh', () {
      // Nothing sorts between a rank and that same rank plus an 'a', so
      // `rankBetween` refuses such a bound. A document arriving from another
      // version of this app must not be able to make a note unsortable.
      final order = orderOf([
        line('milk', rank: 'na'),
        line('bread', rank: 'x'),
      ]);

      check(order.ranksOwed).length.equals(1);
      check(words(order.canonical)).deepEquals(['milk', 'bread']);
    });

    test('and so is one written in something other than the alphabet', () {
      final order = orderOf([
        line('milk', rank: 'A7'),
        line('bread', rank: 'x'),
      ]);

      check(order.ranksOwed).length.equals(1);
      check(words(order.canonical)).deepEquals(['milk', 'bread']);
    });

    test('every rank it mints is one it could mint against again', () {
      final order = orderOf([line('milk'), line('bread'), line('jam')]);

      for (final rank in order.ranksOwed.values) {
        check(() => rankBetween(rank, null)).returnsNormally();
        check(() => rankBetween(null, rank)).returnsNormally();
      }
    });
  });

  group('what a line carries with it', () {
    test('an unindented line takes the run nested under it', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
        line('pears', indented: true, rank: 'd'),
        line('bread', rank: 'e'),
      ]);

      final group = ChecklistOrder(lines).groupOf(lines.first);

      check(words(group)).deepEquals(['fruit', 'apples', 'pears']);
    });

    test('it takes them wherever the note holds them', () {
      // The run is read in the note's own order, not in the document's: a
      // ticked child has sunk out of its parent's neighbourhood.
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('pears', indented: true, rank: 'd'),
        line('apples', checked: true, indented: true, rank: 'c'),
      ]);

      final group = ChecklistOrder(lines).groupOf(lines.first);

      check(words(group)).deepEquals(['fruit', 'apples', 'pears']);
    });

    test('a nested line carries nothing: one level is all there is', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
        line('pears', indented: true, rank: 'd'),
      ]);

      final group = ChecklistOrder(lines).groupOf(lines[1]);

      check(words(group)).deepEquals(['apples']);
    });
  });

  group('what a nested line belongs to', () {
    test('the nearest unindented line above it in the note\'s order', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
        line('pears', indented: true, rank: 'd'),
      ]);

      check(
        ChecklistOrder(lines).parentOf(lines[2])?.delta!.toPlainText(),
      ).equals('fruit');
    });

    test('which is not the line above it in the document', () {
      // `apples` is ticked and has sunk, so the line above it in the
      // document is a ticked line it has nothing to do with.
      final lines = noteOf([
        line('bread', rank: 'e'),
        line('fruit', rank: 'b'),
        line('jam', checked: true, rank: 'f'),
        line('apples', checked: true, indented: true, rank: 'c'),
      ]);

      check(
        ChecklistOrder(lines).parentOf(lines[3])?.delta!.toPlainText(),
      ).equals('fruit');
    });

    test('a line nested under nothing is an orphan', () {
      final lines = noteOf([
        line('apples', indented: true, rank: 'c'),
        line('fruit', rank: 'd'),
      ]);

      check(words(ChecklistOrder(lines).orphans)).deepEquals(['apples']);
    });

    test('and a note that nests nothing has none', () {
      final lines = noteOf([line('milk'), line('bread')]);

      check(ChecklistOrder(lines).orphans).isEmpty();
    });
  });

  group('what may take a level, and what may give one up', () {
    test('the first line of the note may not: there is nothing above', () {
      final lines = noteOf([line('milk'), line('bread')]);

      check(ChecklistOrder(lines).canIndent(lines.first)).isFalse();
    });

    test('the line under it may', () {
      final lines = noteOf([line('milk'), line('bread')]);

      check(ChecklistOrder(lines).canIndent(lines[1])).isTrue();
    });

    test('a line with lines nested under it may not', () {
      final lines = noteOf([
        line('milk', rank: 'b'),
        line('fruit', rank: 'c'),
        line('apples', indented: true, rank: 'd'),
      ]);

      check(ChecklistOrder(lines).canIndent(lines[1])).isFalse();
    });

    test('and a line already nested may not go deeper', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
      ]);

      final order = ChecklistOrder(lines);
      check(order.canIndent(lines[1])).isFalse();
      check(order.canOutdent(lines[1])).isTrue();
    });

    test('the first unticked line may not, whatever has sunk above it', () {
      final lines = noteOf([
        line('milk', rank: 'd'),
        line('bread', checked: true, rank: 'b'),
      ]);

      check(ChecklistOrder(lines).canIndent(lines.first)).isFalse();
    });

    test('a ticked line may take neither: its place is not its own', () {
      final lines = noteOf([
        line('milk', rank: 'b'),
        line('bread', checked: true, rank: 'c'),
      ]);

      final order = ChecklistOrder(lines);
      check(order.canIndent(lines[1])).isFalse();
      check(order.canOutdent(lines[1])).isFalse();
    });
  });

  group('the units a drag moves among', () {
    test('a family is one unit while the line heading it is dragged', () {
      // It has children to carry, so it aims between families: landing
      // inside one would leave them at two levels.
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
        line('bread', rank: 'd'),
      ]);

      final units = ChecklistOrder(lines).unitsFor(lines.first);

      check(units.map(words)).deepEquals([
        ['fruit', 'apples'],
        ['bread'],
      ]);
    });

    test('a line heading none aims at the gaps inside one', () {
      // `bread` carries nothing, so it may be dropped between `fruit` and
      // `apples` and come out nested under `fruit`.
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
        line('bread', rank: 'd'),
      ]);

      final units = ChecklistOrder(lines).unitsFor(lines[2]);

      check(units.map(words)).deepEquals([
        ['fruit'],
        ['apples'],
        ['bread'],
      ]);
    });

    test('and so does a nested line dragged out of one', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
        line('pears', indented: true, rank: 'd'),
      ]);

      final units = ChecklistOrder(lines).unitsFor(lines[1]);

      check(units.map(words)).deepEquals([
        ['fruit'],
        ['apples'],
        ['pears'],
      ]);
    });

    test('a parent whose only child is ticked heads no family', () {
      // The drag lives in the unticked run, and there is nothing left of
      // that family in it to carry.
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', checked: true, indented: true, rank: 'c'),
        line('bread', rank: 'd'),
      ]);

      final units = ChecklistOrder(lines).unitsFor(lines.first);

      check(units.map(words)).deepEquals([
        ['fruit'],
        ['bread'],
      ]);
    });

    test('the ticked lines are no unit at all', () {
      final lines = noteOf([
        line('milk', rank: 'b'),
        line('bread', checked: true, rank: 'c'),
      ]);

      final units = ChecklistOrder(lines).unitsFor(lines.first);

      check(units.map(words)).deepEquals([
        ['milk'],
      ]);
    });

    test('and a ticked line has none to move among', () {
      final lines = noteOf([
        line('milk', rank: 'b'),
        line('bread', checked: true, rank: 'c'),
      ]);

      check(ChecklistOrder(lines).unitsFor(lines[1])).isEmpty();
    });
  });

  group('the level a drop lands at', () {
    /// The rule, over the reading order a drop would leave behind.
    int levelAfter(List<Node> reading, List<Node> unit) =>
        ChecklistOrder.indentAfterDrop(reading, unit);

    test('a line whose next line is nested is nested itself', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('bread', rank: 'c'),
        line('apples', indented: true, rank: 'd'),
      ]);

      check(levelAfter(lines, [lines[1]])).equals(1);
    });

    test('and one whose next line is flat is flat', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('bread', rank: 'c'),
        line('jam', rank: 'd'),
      ]);

      check(levelAfter(lines, [lines[1]])).equals(0);
    });

    test('the end of the run is flat: there is nothing below to read', () {
      // Which is the bottom of a family too — a line dropped between a
      // family's last child and what follows lands flat, because what
      // follows is not nested.
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
        line('bread', rank: 'd'),
      ]);

      check(levelAfter(lines, [lines[2]])).equals(0);
    });

    test('a run carrying children is flat whatever stands below it', () {
      // One level is all there is, so a family that nested would leave its
      // children at two. The only reading that offers it a nested line
      // below is one the note arrived holding.
      final lines = noteOf([
        line('bread', rank: 'c'),
        line('pears', indented: true, rank: 'd'),
        line('apples', indented: true, rank: 'e'),
      ]);

      check(levelAfter(lines, [lines[0], lines[1]])).equals(0);
    });

    test('a line the reading does not hold takes no level', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
      ]);
      final elsewhere = noteOf([line('bread', rank: 'd')]);

      check(levelAfter(lines, elsewhere)).equals(0);
    });
  });

  group('the rows the note draws that the document does not hold', () {
    test('the header stands above the first ticked line', () {
      final lines = noteOf([
        line('milk', rank: 'b'),
        line('bread', checked: true, rank: 'c'),
        line('jam', checked: true, rank: 'd'),
      ]);

      final order = ChecklistOrder(lines);
      check(order.headsTheCheckedSection(lines[1])).isTrue();
      check(order.headsTheCheckedSection(lines[2])).isFalse();
      check(order.headsTheCheckedSection(lines[0])).isFalse();
    });

    test('a ticked child is preceded by a copy of its parent', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', checked: true, indented: true, rank: 'c'),
      ]);

      check(
        ChecklistOrder(lines).drawnParentFor(lines[1])?.delta!.toPlainText(),
      ).equals('fruit');
    });

    test('two ticked children of one parent read under one copy', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', checked: true, indented: true, rank: 'c'),
        line('pears', checked: true, indented: true, rank: 'd'),
      ]);

      final order = ChecklistOrder(lines);
      check(order.drawnParentFor(lines[1])).isNotNull();
      check(order.drawnParentFor(lines[2])).isNull();
    });

    test('a child whose parent sank with it needs no copy', () {
      final lines = noteOf([
        line('bread', rank: 'e'),
        line('fruit', checked: true, rank: 'b'),
        line('apples', checked: true, indented: true, rank: 'c'),
      ]);

      check(ChecklistOrder(lines).drawnParentFor(lines[2])).isNull();
    });

    test('and an unticked nested line is never given one', () {
      final lines = noteOf([
        line('fruit', rank: 'b'),
        line('apples', indented: true, rank: 'c'),
      ]);

      check(ChecklistOrder(lines).drawnParentFor(lines[1])).isNull();
    });
  });
}
