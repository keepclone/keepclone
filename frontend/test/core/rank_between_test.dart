import 'dart:math';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/util/rank_between.dart';

/// A list kept in order by rank strings, which is what a manually ordered
/// note list is (`doc/adr/0015-ordering-via-rank-strings.md`).
///
/// It is also the generator for the properties below: every rank in it came
/// out of [rankBetween], so the corpus stays inside that function's
/// precondition that no bound ends in 'a'.
class _RankedList {
  final List<String> ranks = [];

  /// Inserts at [index] the way dropping an item onto that row would.
  String insertAt(int index) {
    final previous = index > 0 ? ranks[index - 1] : null;
    final next = index < ranks.length ? ranks[index] : null;
    final rank = rankBetween(previous, next);
    ranks.insert(index, rank);
    return rank;
  }
}

void main() {
  // Fixed so that a failure is reproducible. Nothing depends on the value.
  const seed = 20260811;
  const rounds = 200;

  void checkStrictlyAscending(List<String> ranks, {required String because}) {
    for (var index = 1; index < ranks.length; index++) {
      final order = ranks[index - 1].compareTo(ranks[index]);
      check(
        because: '$because: ${ranks[index - 1]} < ${ranks[index]}',
        order,
      ).isLessThan(0);
    }
  }

  test('a new rank sorts strictly between the two it was given', () {
    final random = Random(seed);
    final list = _RankedList();

    for (var round = 0; round < rounds; round++) {
      final index = random.nextInt(list.ranks.length + 1);
      final previous = index > 0 ? list.ranks[index - 1] : null;
      final next = index < list.ranks.length ? list.ranks[index] : null;

      final rank = list.insertAt(index);

      if (previous != null) {
        final order = previous.compareTo(rank);
        check(because: 'inserted after $previous: $rank', order).isLessThan(0);
      }
      if (next != null) {
        final order = rank.compareTo(next);
        check(because: 'inserted before $next: $rank', order).isLessThan(0);
      }
      // Feeding a rank ending in 'a' back in is outside the contract, so a
      // generated one would make every later round meaningless.
      final endsInA = rank.endsWith('a');
      check(because: 'a rank may not end in a: $rank', endsInA).isFalse();
    }

    checkStrictlyAscending(list.ranks, because: 'after $rounds insertions');
  });

  test('inserting at one position over and over keeps the ranks apart', () {
    final list = _RankedList();
    list.insertAt(0);
    list.insertAt(1);

    // The worst case for this scheme: every item lands between the same two
    // neighbours, so the rank has to grow rather than find room.
    for (var round = 0; round < rounds; round++) {
      list.insertAt(1);
    }

    checkStrictlyAscending(list.ranks, because: 'all inserted at position 1');
    final distinct = list.ranks.toSet();
    check(distinct.length).equals(list.ranks.length);
  });

  test('a missing previous rank means the front of the list', () {
    final list = _RankedList();
    list.insertAt(0);

    for (var round = 0; round < rounds; round++) {
      list.insertAt(0);
    }

    checkStrictlyAscending(list.ranks, because: 'all inserted at the front');
  });

  test('a missing next rank means the end of the list', () {
    final list = _RankedList();
    list.insertAt(0);

    for (var round = 0; round < rounds; round++) {
      list.insertAt(list.ranks.length);
    }

    checkStrictlyAscending(list.ranks, because: 'all appended');
  });

  test('the first rank of an empty list sits mid-alphabet', () {
    // Room on both sides, which is what makes the first insertion at either
    // end cheap.
    check(rankBetween(null, null)).equals('n');
  });

  test('the documented examples hold', () {
    check(rankBetween(null, 'n')).equals('g');
    check(rankBetween('n', null)).equals('u');
    check(rankBetween('m', 'n')).equals('mn');
    check(rankBetween('n', 'nb')).equals('nan');
    check(rankBetween('n', 'naz')).equals('nam');
  });

  test('an upper bound ending in a is refused, not answered', () {
    // 'aa' extends 'a', so a rank between the two would have to extend 'a'
    // as well and then continue below 'a', the lowest character there is.
    // Nothing sorts there, and answering anyway would return a rank above
    // the upper bound and reorder the list on every device.
    check(() => rankBetween('a', 'aa')).throws<ArgumentError>();
  });

  test('a lower bound ending in a is refused as well', () {
    // Harmless on its own - the answer would be correct - but it means a
    // rank nothing here produced was stored, and it breaks as soon as the
    // next insertion lands above it instead of below.
    check(() => rankBetween('na', 'nb')).throws<ArgumentError>();
  });

  test('a rank written outside the alphabet is refused', () {
    // It would not fail, which is the problem: code units compare fine, so
    // an upper-case rank sorts below every lower-case one and the list is
    // quietly wrong.
    check(() => rankBetween('n', 'nZ')).throws<ArgumentError>();
    check(() => rankBetween('N', null)).throws<ArgumentError>();
    check(() => rankBetween(null, 'n1')).throws<ArgumentError>();
  });

  test('an empty rank means the same as no rank at all', () {
    final fromEmpty = rankBetween('', 'n');
    final fromNull = rankBetween(null, 'n');
    check(fromEmpty).equals(fromNull);
  });

  test('the refusal names the parameter and the rank', () {
    final error = check(() => rankBetween('n', 'na')).throws<ArgumentError>();
    error.has((it) => it.name, 'name').equals('nextRank');
    error.has((it) => it.invalidValue, 'invalidValue').equals('na');
  });
}
