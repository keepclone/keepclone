import 'dart:ui' show TextRange;

import 'line_starts.dart';
import 'note_text.dart';
import 'text_delta.dart';

/// Where the input method's open composing region stands once a field's
/// text is written from `before` to `after`, or [TextRange.empty] when
/// its characters no longer stand anywhere. Positions are **units**.
///
/// Android restarts the input method when a written value's region
/// differs from the open one in length or in any character (the pinned
/// engine's `TextInputPlugin.composingChanged`), so a region carried
/// here is one a write never restarts it over. The region follows the
/// one change [diffTexts] finds: shifted when the change ends at or
/// before it, kept when the change starts at or after its end, cleared
/// when the change reaches into it.
///
/// **A change against either end of the word is part of the word** when
/// it leaves a letter touching it — anything but whitespace or
/// punctuation. `Wond` becoming `Wonder` or `xWond` clears the region;
/// `Wond tail` and `REMOTE Wond` keep it. A region kept over `Wond`
/// inside `Wonder` would let the keyboard's next suggestion replace
/// `Wond` and leave the `er` behind it: doubled letters.
///
/// **A carried region names the same characters by construction**, and
/// no comparison of them is needed: the diff is exact, so everything
/// before its start and everything after its end is common to both
/// texts. A change it places inside the word where another reading
/// would place it beside the word is cleared, which costs the keyboard
/// its state for the word and never a character.
TextRange carriedRegion(
  TextRange region, {
  required String before,
  required String after,
}) {
  if (!_isOpen(region, before)) {
    return TextRange.empty;
  }
  final change = diffTexts(before, after);
  final carried = _throughChange(region, change);
  if (carried == null || _joinsTheWord(change, region, carried, after)) {
    return TextRange.empty;
  }
  return carried;
}

/// [carriedRegion] for a checklist row's field, whose text is line
/// `line` of the body: `region` is in the row's units, `before` and
/// `after` are the whole body.
///
/// Carried through the body rather than through the row's own text,
/// because a row's field is kept by its line: when a line above is
/// added or removed, the characters move to another line and so to
/// another field, and this field's region is cleared even where its
/// new text happens to read the same.
TextRange carriedRowRegion(
  TextRange region, {
  required String before,
  required String after,
  required int line,
}) {
  if (!region.isValid) {
    return TextRange.empty;
  }
  final from = lineStartUnits(before, line);
  final carried = carriedRegion(
    TextRange(start: from + region.start, end: from + region.end),
    before: before,
    after: after,
  );
  if (!carried.isValid || lineAtUnits(after, carried.start) != line) {
    return TextRange.empty;
  }
  final to = lineStartUnits(after, line);
  return TextRange(start: carried.start - to, end: carried.end - to);
}

/// Where a caret at `offset` in `before` stands in `after`: before the
/// change it stays, after it it moves with the text, and inside it it
/// lands at the end of what was put there.
int carriedOffset(int offset, {required String before, required String after}) {
  final change = diffTexts(before, after);
  if (offset <= change.start) {
    return offset;
  }
  if (offset >= change.removedEnd) {
    return offset + _shiftOf(change);
  }
  return change.start + change.inserted.length;
}

bool _isOpen(TextRange region, String text) =>
    region.isValid && !region.isCollapsed && region.end <= text.length;

TextRange? _throughChange(TextRange region, TextDelta change) {
  if (change.start >= region.end) {
    return region;
  }
  if (change.removedEnd <= region.start) {
    final shift = _shiftOf(change);
    return TextRange(start: region.start + shift, end: region.end + shift);
  }
  return null;
}

/// Whether the change touched an end of the region and left a letter
/// against it in `after`.
bool _joinsTheWord(
  TextDelta change,
  TextRange region,
  TextRange carried,
  String after,
) {
  if (change.isEmpty) {
    return false;
  }
  if (change.start == region.end) {
    return carried.end < after.length &&
        _isLetter(after.substring(carried.end).runes.first);
  }
  if (change.removedEnd == region.start) {
    return carried.start > 0 &&
        _isLetter(after.substring(0, carried.start).runes.last);
  }
  return false;
}

final _separator = RegExp(r'[\s\p{P}]', unicode: true);

bool _isLetter(int rune) => !_separator.hasMatch(String.fromCharCode(rune));

int _shiftOf(TextDelta change) =>
    change.inserted.length - (change.removedEnd - change.start);
