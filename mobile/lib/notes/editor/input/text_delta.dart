import 'scalar_offsets.dart';

/// What one reported value changed: the stretch of the old text that is
/// gone, and the text now in its place. Positions are **units**.
final class TextDelta {
  const TextDelta({
    required this.start,
    required this.removedEnd,
    required this.inserted,
  });

  /// The first unit that differs.
  final int start;

  /// One past the last unit of the old text that is gone.
  final int removedEnd;

  /// What was put there instead; empty for a pure deletion.
  final String inserted;

  bool get isEmpty => start == removedEnd && inserted.isEmpty;

  @override
  String toString() =>
      'TextDelta($start..$removedEnd -> ${inserted.length} units)';
}

/// The one stretch that differs between two texts.
///
/// A common prefix and a common suffix are taken off and what is left in
/// the middle is the change. That is deliberately **not the smallest**
/// description of every edit — a word replaced by one sharing letters
/// keeps those letters in the prefix — but it is the description the
/// input method's own edit produced, and it never reports a change
/// outside the range the input method touched. `teh ` corrected to
/// `the ` reaches the core as `eh` becoming `he`, not as a whole word
/// rewritten, which is what keeps another device's concurrent edit
/// inside that word alive.
///
/// **Both boundaries are snapped off a surrogate pair.** A prefix that
/// ended between a high and a low surrogate would name an offset the
/// core cannot take, and the pair is exactly where autocorrect over an
/// emoji lands.
///
/// [caret] is where the value's collapsed caret ended up, in units, or
/// null when there is none or it is a range. It settles a delta the
/// prefix and suffix walk cannot: typing `a` into `aaa` reads as an
/// insertion at 3 however it was typed, and the caret is the only thing
/// that says which `a` the person made. Naming the position they typed
/// at is what makes the CRDT put the character where they meant it,
/// and what makes it agree with the anchor held at that same caret.
TextDelta diffTexts(String before, String after, {int? caret}) {
  final spanning = _spanningDiff(before, after);
  if (caret == null) {
    return spanning;
  }
  return _asTheCaretImplies(spanning, before, after, caret) ?? spanning;
}

/// The same change described at the caret, when that describes it
/// exactly. Null when it does not, which is every unambiguous edit.
TextDelta? _asTheCaretImplies(
  TextDelta delta,
  String before,
  String after,
  int caret,
) {
  if (delta.inserted.isNotEmpty && delta.start == delta.removedEnd) {
    final start = caret - delta.inserted.length;
    if (start < 0 || start > before.length || isLowSurrogateAt(before, start)) {
      return null;
    }
    final rebuilt =
        before.substring(0, start) + delta.inserted + before.substring(start);
    return rebuilt == after
        ? TextDelta(start: start, removedEnd: start, inserted: delta.inserted)
        : null;
  }
  if (delta.inserted.isEmpty && delta.removedEnd > delta.start) {
    final removed = delta.removedEnd - delta.start;
    final end = caret + removed;
    if (caret < 0 ||
        end > before.length ||
        isLowSurrogateAt(before, caret) ||
        isLowSurrogateAt(before, end)) {
      return null;
    }
    final rebuilt = before.substring(0, caret) + before.substring(end);
    return rebuilt == after
        ? TextDelta(start: caret, removedEnd: end, inserted: '')
        : null;
  }
  return null;
}

TextDelta _spanningDiff(String before, String after) {
  final shortest = before.length < after.length ? before.length : after.length;
  var start = 0;
  while (start < shortest &&
      before.codeUnitAt(start) == after.codeUnitAt(start)) {
    start += 1;
  }
  if (isLowSurrogateAt(before, start)) {
    start -= 1;
  }

  var fromEnd = 0;
  final remaining = shortest - start;
  while (fromEnd < remaining &&
      before.codeUnitAt(before.length - 1 - fromEnd) ==
          after.codeUnitAt(after.length - 1 - fromEnd)) {
    fromEnd += 1;
  }
  var removedEnd = before.length - fromEnd;
  var insertedEnd = after.length - fromEnd;
  // The suffix was walked backwards, so the boundary to repair is where
  // it starts: a low surrogate on that position means the pair is split.
  if (isLowSurrogateAt(before, removedEnd) ||
      isLowSurrogateAt(after, insertedEnd)) {
    removedEnd += 1;
    insertedEnd += 1;
  }

  return TextDelta(
    start: start,
    removedEnd: removedEnd,
    inserted: after.substring(start, insertedEnd),
  );
}
