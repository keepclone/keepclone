import 'dart:ui' show TextRange;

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
/// **A change against either end of the word leaves the word** as it
/// was: `Wond` becoming `Wonder`, `xWond` or `Wondtail` keeps `Wond`
/// composing. The caret stays before text another device inserts at it
/// (the core's anchor), so the keyboard goes on offering the word being
/// typed; a suggestion taken replaces `Wond` and leaves what landed
/// after it: `Wonder er`.
///
/// **A carried region names the same characters by construction**, and
/// no comparison of them is needed: the diff is exact, so everything
/// before its start and everything after its end is common to both
/// texts. A change it places inside the word where another reading
/// would place it beside the word is cleared, which costs the keyboard
/// its state for the word and never a character. Where the same word
/// stands twice the diff can carry the region onto the other one while
/// the caret stays on the word being typed; the controller writing the
/// two together clears a region its caret does not touch
/// (`NoteBodyController.writeValue`).
TextRange carriedRegion(
  TextRange region, {
  required String before,
  required String after,
}) {
  if (!_isOpen(region, before)) {
    return TextRange.empty;
  }
  return _throughChange(region, diffTexts(before, after)) ?? TextRange.empty;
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

int _shiftOf(TextDelta change) =>
    change.inserted.length - (change.removedEnd - change.start);
