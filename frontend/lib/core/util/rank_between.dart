const startAlphabet = 97; // = 'a'.codeUnits[0];
const beforeAlphabet = startAlphabet - 1;
const endAlphabet = 122; // = 'z'.codeUnits[0];
const behindAlphabet = endAlphabet + 1;

/// Calculates the middle string between [prevRank] and [nextRank], i.e.
/// the string lexicographically ordered between them.
///
/// Setting either one to `null` represents inserting at the beginning or end.
///
/// Neither rank may end in the alphabet's lowest character, 'a'. Nothing
/// sorts strictly between a string and that same string plus an 'a': a value
/// in between would have to extend it and then continue below 'a'. Such
/// a pair has no answer at all, so the only honest response is to refuse it
/// — answering would return a rank above [nextRank] and put the list out of
/// order on every device it syncs to.
///
/// Only [nextRank] can strand an insertion that way, but a [prevRank] ending
/// in 'a' is the same corruption caught one drag earlier, since every rank
/// becomes some later insertion's [nextRank]. Holding the invariant costs
/// nothing: no rank this function returns ends in 'a'.
///
/// Throws [ArgumentError] if either rank ends in the alphabet's lowest
/// character, or is written in anything but the alphabet. An empty rank is
/// allowed, and means what `null` means.
///
/// Using strings to indicate order (rank) allows inserting an item between two
/// other items in (almost) O(1) (instead of O(n) when using integers, where
/// we would need to update the ranks of subsequent items).
///
/// Examples:
/// ```
/// // initial
/// rankBetween(null, null) // ==> 'n'
///
/// // insert before
/// rankBetween(null, 'n') // ==> 'g'
///
/// // insert after
/// rankBetween('n', null) // ==> 'u'
///
/// // other
/// rankBetween('m', 'n') // ==> 'mn'
/// rankBetween('n', 'nb') // ==> 'nan'
/// rankBetween('n', 'naz') // ==> 'nam'
/// ```
///
/// Worst case items are inserted in order. The rank-string then increases its
/// length every 4th element (depending on the alphabet). It is possible to
/// re-balance the rank-strings while keeping the order to minimize the lengths.
///
/// See https://stackoverflow.com/a/38927158/386201
/// And our dart implementation: https://stackoverflow.com/a/74039347/386201
String rankBetween(String? prevRank, String? nextRank) {
  _requireInsertableBound(prevRank, 'prevRank');
  _requireInsertableBound(nextRank, 'nextRank');

  final prev = (prevRank ?? '').codeUnits;
  final next = (nextRank ?? '').codeUnits;

  var pos = 0, p = 0, n = 0;

  for (pos = 0; p == n; pos++) {
    // find leftmost non-matching character
    p = pos < prev.length ? prev[pos] : beforeAlphabet;
    n = pos < next.length ? next[pos] : behindAlphabet;
  }
  final str = prev.take(pos - 1).toList(); // copy identical part of string
  if (p == beforeAlphabet) {
    // prev string equals beginning of next
    while (n == startAlphabet) {
      // next character is 'a'
      n = pos < next.length
          ? next[pos++]
          : behindAlphabet; // get char from next
      str.add(startAlphabet); // insert an 'a' to match the 'a'
    }
    if (n == startAlphabet + 1) {
      // next character is 'b'
      str.add(startAlphabet); // insert an 'a' to match the 'b'
      n = behindAlphabet;
    }
  } else if (p + 1 == n) {
    // found consecutive characters
    str.add(p); // insert character from prev
    n = behindAlphabet;
    // while p='z'
    while ((p = pos < prev.length ? prev[pos++] : beforeAlphabet) ==
        endAlphabet) {
      str.add(endAlphabet); // insert 'z' to match 'z'
    }
  }
  str.add(((p + n) / 2).ceil()); // append middle character
  return String.fromCharCodes(str);
}

/// Refuses a bound this ordering cannot use.
///
/// Such a bound means a rank was stored that [rankBetween] never produced,
/// so the caller is the thing that is wrong. Failing at the insertion is the
/// last point where that is still visible: the rank this would otherwise
/// return sorts outside its own bounds, and once pushed, it reorders the
/// list on every device in the account.
///
/// An empty rank is not refused - it means what `null` means, no bound on
/// that side, and that is how the algorithm below reads it.
void _requireInsertableBound(String? rank, String parameter) {
  if (rank == null || rank.isEmpty) return;
  _requireAlphabet(rank, parameter);
  _requireRoomBeneath(rank, parameter);
}

/// A rank is written in the alphabet and nothing else.
///
/// Anything outside it compares against the neighbours by code unit all the
/// same, so a stray character does not fail - it just sorts somewhere nobody
/// intended.
void _requireAlphabet(String rank, String parameter) {
  for (final character in rank.codeUnits) {
    if (character >= startAlphabet && character <= endAlphabet) continue;
    final lowest = String.fromCharCode(startAlphabet);
    final highest = String.fromCharCode(endAlphabet);
    throw ArgumentError.value(
      rank,
      parameter,
      "a rank is written in '$lowest' to '$highest' alone",
    );
  }
}

/// A rank may not end in the alphabet's lowest character.
///
/// There is nowhere left below it: a value between such a rank and the
/// string it extends would have to extend that string too, and then carry
/// on below the lowest character there is.
void _requireRoomBeneath(String rank, String parameter) {
  final lastCharacter = rank.codeUnits.last;
  if (lastCharacter != startAlphabet) return;
  final lowest = String.fromCharCode(startAlphabet);
  throw ArgumentError.value(
    rank,
    parameter,
    "a rank may not end in '$lowest': nothing sorts between a string and "
    "that same string plus a '$lowest'",
  );
}
