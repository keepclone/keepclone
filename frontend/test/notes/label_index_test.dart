import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_index.dart';

/// The resolution rules, tested on their own.
///
/// These are the failures that never announce themselves: comparing a raw
/// label id against a canonical one does not crash, it just quietly returns
/// the wrong notes.
void main() {
  final time = DateTime.utc(2026, 8, 1);

  LabelIndex indexOf(List<LabelEntry> entries) =>
      LabelIndex({for (final entry in entries) entry.id: entry});

  test('filtering resolves the ids on both sides', () {
    // A note kept the id it was given; the drawer offers the id that won a
    // merge. Compare them raw and the note silently disappears from its own
    // label.
    final index = indexOf([
      ActiveLabel(id: 'winner', updatedAt: time, name: 'work'),
      MergedLabel(id: 'loser', updatedAt: time, into: 'winner'),
    ]);

    check(index.carriesLabel(['loser'], 'winner')).isTrue();
    check(index.carriesLabel(['winner'], 'loser')).isTrue();
  });

  test('an alias chain resolves to the entry at the end of it', () {
    final index = indexOf([
      ActiveLabel(id: 'c', updatedAt: time, name: 'work'),
      MergedLabel(id: 'b', updatedAt: time, into: 'c'),
      MergedLabel(id: 'a', updatedAt: time, into: 'b'),
    ]);

    check(index.resolve('a')).isNotNull().has((e) => e.id, 'id').equals('c');
    check(index.nameOf('a')).equals('work');
  });

  test('a merge cycle resolves to nothing instead of hanging', () {
    final index = indexOf([
      MergedLabel(id: 'a', updatedAt: time, into: 'b'),
      MergedLabel(id: 'b', updatedAt: time, into: 'a'),
    ]);

    check(index.resolve('a')).isNull();
  });

  test('an id this device has never heard of resolves to nothing', () {
    // A note can arrive before the labels record explaining it. That is a
    // real state, not a bug, and it must not throw.
    final index = indexOf([]);

    check(index.resolve('unknown')).isNull();
    check(index.nameOf('unknown')).isNull();
    check(index.carriesLabel(['unknown'], 'unknown')).isFalse();
  });

  test('a trashed label shows nowhere but is still referenced', () {
    final index = indexOf([
      TrashedLabel(id: 'gone', updatedAt: time, name: 'work'),
    ]);

    // Nothing displays it, and the drawer no longer offers it...
    check(index.activeOf(['gone'])).isEmpty();
    check(index.nameOf('gone')).isNull();
    check(index.active).isEmpty();
    check(index.trashed.map((e) => e.name)).deepEquals(['work']);
    // ...but the reference is intact, which is what makes restoring it put
    // the label back on exactly the notes that had it.
    check(index.carriesLabel(['gone'], 'gone')).isTrue();
  });

  test('a purged id still resolves, to a marker with no name', () {
    // The four states exist so there is never a missing-label state to
    // mistake for a bug.
    final index = indexOf([PurgedLabel(id: 'gone', updatedAt: time)]);

    check(index.resolve('gone')).isA<PurgedLabel>();
    check(index.nameOf('gone')).isNull();
  });

  test('a note holding both sides of a merge shows one chip', () {
    final index = indexOf([
      ActiveLabel(id: 'winner', updatedAt: time, name: 'work'),
      MergedLabel(id: 'loser', updatedAt: time, into: 'winner'),
    ]);

    check(
      index.activeOf(['loser', 'winner']).map((e) => e.id),
    ).deepEquals(['winner']);
  });

  test('every list of labels comes out in display order', () {
    // The one rule, checked on every way out of here: no screen sorts, so a
    // list that left unsorted would show up as one drawer disagreeing with
    // one note card and nobody knowing which was right.
    final index = indexOf([
      ActiveLabel(id: 'z', updatedAt: time, name: 'zebra'),
      ActiveLabel(id: 'a', updatedAt: time, name: 'Apple'),
      ActiveLabel(id: 'm', updatedAt: time, name: 'mango'),
      TrashedLabel(id: 't2', updatedAt: time, name: 'winter'),
      TrashedLabel(id: 't1', updatedAt: time, name: 'autumn'),
    ]);

    check(
      index.active.map((e) => e.name),
    ).deepEquals(['Apple', 'mango', 'zebra']);
    check(index.trashed.map((e) => e.name)).deepEquals(['autumn', 'winter']);
    // Including a note's own labels, whatever order its ids arrived in.
    check(
      index.activeOf(['z', 'm', 'a']).map((e) => e.name),
    ).deepEquals(['Apple', 'mango', 'zebra']);
  });

  test('an accented label sorts with its base letter', () {
    // Checked here and not only on the comparator, because this is the
    // boundary every screen actually reads.
    final index = indexOf([
      ActiveLabel(id: '1', updatedAt: time, name: 'Zoo'),
      ActiveLabel(id: '2', updatedAt: time, name: 'Ärzte'),
      ActiveLabel(id: '3', updatedAt: time, name: 'Apfel'),
      TrashedLabel(id: '4', updatedAt: time, name: 'Übel'),
      TrashedLabel(id: '5', updatedAt: time, name: 'Uhr'),
    ]);

    check(
      index.active.map((e) => e.name),
    ).deepEquals(['Apfel', 'Ärzte', 'Zoo']);
    check(index.trashed.map((e) => e.name)).deepEquals(['Übel', 'Uhr']);
    check(
      index.activeOf(['1', '2', '3']).map((e) => e.name),
    ).deepEquals(['Apfel', 'Ärzte', 'Zoo']);
  });

  test('case does not split labels into two blocks', () {
    final index = indexOf([
      ActiveLabel(id: '1', updatedAt: time, name: 'Work'),
      ActiveLabel(id: '2', updatedAt: time, name: 'admin'),
      ActiveLabel(id: '3', updatedAt: time, name: 'Books'),
    ]);

    check(
      index.active.map((e) => e.name),
    ).deepEquals(['admin', 'Books', 'Work']);
  });

  group('findByName', () {
    test('a name found is a name reused, whatever its case', () {
      final index = indexOf([
        ActiveLabel(id: 'w', updatedAt: time, name: 'Work'),
      ]);

      check(
        index.findByName('work'),
      ).isNotNull().has((e) => e.id, 'id').equals('w');
      check(index.findByName('  Work  ')).isNotNull();
      check(index.findByName('werk')).isNull();
    });

    test('an accent does not make a second label', () {
      // The failure this rule closes: "Strasse" sorts beside "Straße" and
      // used to count as a different name, so typing it minted a new id.
      final index = indexOf([
        ActiveLabel(id: 's', updatedAt: time, name: 'Straße'),
      ]);

      check(
        index.findByName('Strasse'),
      ).isNotNull().has((e) => e.id, 'id').equals('s');
      check(index.findByName('STRASSE')).isNotNull();
    });

    test('a trashed name is found, so restoring beats duplicating', () {
      final index = indexOf([
        TrashedLabel(id: 'gone', updatedAt: time, name: 'Zürich'),
      ]);

      check(index.findByName('zurich')).isA<TrashedLabel>();
    });

    test('an entry with no name answers to nothing, not even to ""', () {
      final index = indexOf([
        MergedLabel(id: 'loser', updatedAt: time, into: 'winner'),
        PurgedLabel(id: 'gone', updatedAt: time),
      ]);

      check(index.findByName('')).isNull();
      check(index.findByName('   ')).isNull();
    });
  });

  test('taking a label off a note finds every id that means it', () {
    final index = indexOf([
      ActiveLabel(id: 'winner', updatedAt: time, name: 'work'),
      MergedLabel(id: 'loser', updatedAt: time, into: 'winner'),
    ]);

    check(
      index.idsResolvingTo(['loser', 'winner', 'other'], 'winner'),
    ).deepEquals(['loser', 'winner']);
  });
}
