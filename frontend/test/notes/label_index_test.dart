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
