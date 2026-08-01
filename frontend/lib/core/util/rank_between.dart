const startAlphabet = 97; // = 'a'.codeUnits[0];
const beforeAlphabet = startAlphabet - 1;
const endAlphabet = 122; // = 'z'.codeUnits[0];
const behindAlphabet = endAlphabet + 1;

/// Calculates the middle string between [prevRank] and [nextRank], i.e.
/// the string lexicographically ordered between them.
///
/// Both [prevRank] and [nextRank] may  not use ‘a’ as right most character.
/// Setting either one to `null` represents inserting at the beginning or end.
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
/// rankBetween('a', 'b') // ==> 'an'
/// rankBetween('a', 'aa') // ==> 'aan'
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
    while (
        (p = pos < prev.length ? prev[pos++] : beforeAlphabet) == endAlphabet) {
      str.add(endAlphabet); // insert 'z' to match 'z'
    }
  }
  str.add(((p + n) / 2).ceil()); // append middle character
  return String.fromCharCodes(str);
}
