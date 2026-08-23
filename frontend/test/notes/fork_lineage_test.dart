import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/fork_lineage.dart';
import 'package:keepclone/notes/domain/note_fork_edge.dart';

/// The walk, on its own.
///
/// It has two rules that look like one — traverse everything, count only what
/// is live — and collapsing them into a single filter is the mistake this
/// file exists to catch: a chain that runs through the trash still links its
/// ends, and a note already in the trash is nobody's dependent.
void main() {
  NoteForkEdge note(String id) =>
      NoteForkEdge(id: id, forkedFromRecordId: null, trashed: false);

  NoteForkEdge copy(String id, {required String of, bool trashed = false}) =>
      NoteForkEdge(id: id, forkedFromRecordId: of, trashed: trashed);

  test('a note nothing forked off has no dependents', () {
    check(liveDependentsByAncestor([note('a'), note('b')])).isEmpty();
  });

  test('a live copy depends on the note it forked off', () {
    final dependents = liveDependentsByAncestor([
      note('original'),
      copy('copy', of: 'original'),
    ]);

    check(dependents['original']).isNotNull().unorderedEquals(['copy']);
    // The copy holds nobody else's past: its own history starts at the fork.
    check(dependents['copy']).isNull();
  });

  test('a trashed copy is nobody\'s dependent', () {
    // It is already on its way out, so nothing it would lose is a cost the
    // user is about to pay.
    final dependents = liveDependentsByAncestor([
      note('original'),
      copy('copy', of: 'original', trashed: true),
    ]);

    check(dependents).isEmpty();
  });

  test('a trashed copy still links its own copy to the original', () {
    // B -> A -> O with A in the trash. Deleting O still takes B's past with
    // it, and a walk that filtered the trash out of its input would say it
    // does not.
    final dependents = liveDependentsByAncestor([
      note('original'),
      copy('middle', of: 'original', trashed: true),
      copy('leaf', of: 'middle'),
    ]);

    check(dependents['original']).isNotNull().unorderedEquals(['leaf']);
    check(dependents['middle']).isNotNull().unorderedEquals(['leaf']);
  });

  test('a copy of a copy depends on both notes above it', () {
    final dependents = liveDependentsByAncestor([
      note('original'),
      copy('middle', of: 'original'),
      copy('leaf', of: 'middle'),
    ]);

    check(
      dependents['original'],
    ).isNotNull().unorderedEquals(['middle', 'leaf']);
    check(dependents['middle']).isNotNull().unorderedEquals(['leaf']);
  });

  test('a copy whose origin is not on the device depends on nothing', () {
    // Every `deleted_elsewhere` copy is in this state by construction: the
    // record it names was purged, so no note here holds its past.
    final dependents = liveDependentsByAncestor([
      copy('restored-edit', of: 'a record that was purged'),
    ]);

    check(dependents).isEmpty();
  });

  test('a cycle terminates rather than hanging', () {
    // Unreachable through the copy path, which writes `forked_from` once and
    // never rewrites it — and cheap to rule out anyway.
    final dependents = liveDependentsByAncestor([
      copy('a', of: 'b'),
      copy('b', of: 'a'),
      copy('self', of: 'self'),
    ]);

    check(dependents['a']).isNotNull().unorderedEquals(['b']);
    check(dependents['b']).isNotNull().unorderedEquals(['a']);
    // A note is not its own dependent: the walk starts having visited it.
    check(dependents['self']).isNull();
  });
}
