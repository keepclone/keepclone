import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/label_entry.dart';

/// The labels record's merge, on its own.
///
/// This is the one record in the system that is *not* applied as a blind
/// overwrite, so it is the one someone will eventually "fix" to match the
/// pattern everywhere else.
void main() {
  final earlier = DateTime.utc(2026, 8, 1, 10);
  final later = DateTime.utc(2026, 8, 1, 11);

  Map<String, LabelEntry> setOf(List<LabelEntry> entries) => {
    for (final entry in entries) entry.id: entry,
  };

  test('labels created concurrently on two devices both survive', () {
    // The reason this is a map of entries rather than one last-write-wins
    // blob: overwriting would drop whichever device pushed first.
    final mine = setOf([
      ActiveLabel(id: 'a', updatedAt: earlier, name: 'work'),
    ]);
    final theirs = setOf([
      ActiveLabel(id: 'b', updatedAt: earlier, name: 'home'),
    ]);

    final merged = mergeLabelEntries(mine, theirs);

    check(merged.keys.toSet()).deepEquals({'a', 'b'});
  });

  test('the newer version of an entry wins', () {
    final mine = setOf([
      ActiveLabel(id: 'a', updatedAt: earlier, name: 'work'),
    ]);
    final theirs = setOf([ActiveLabel(id: 'a', updatedAt: later, name: 'job')]);

    check(
      mergeLabelEntries(mine, theirs)['a'],
    ).isA<ActiveLabel>().has((e) => e.name, 'name').equals('job');
  });

  test(
    'a trashed entry is never dropped by a device holding an older copy',
    () {
      // Dropping it would let the merge resurrect the label from any device
      // that had not caught up. Persistence is the algorithm, not tidiness.
      final trashedHere = setOf([
        TrashedLabel(id: 'a', updatedAt: later, name: 'work'),
      ]);
      final stillActiveThere = setOf([
        ActiveLabel(id: 'a', updatedAt: earlier, name: 'work'),
      ]);

      check(
        mergeLabelEntries(trashedHere, stillActiveThere)['a'],
      ).isA<TrashedLabel>();
    },
  );

  test('a tie resolves the same way whichever side merges', () {
    // Convergence needs a total order: two devices that disagreed about a
    // tie would push each other's version back and forth forever.
    final one = setOf([ActiveLabel(id: 'a', updatedAt: earlier, name: 'work')]);
    final other = setOf([
      TrashedLabel(id: 'a', updatedAt: earlier, name: 'work'),
    ]);

    final forwards = mergeLabelEntries(one, other)['a'];
    final backwards = mergeLabelEntries(other, one)['a'];

    check(
      backwards,
    ).isNotNull().has((e) => e.state, 'state').equals(forwards!.state);
  });
}
