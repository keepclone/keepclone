/// The `#token` the caret is inside, derived from the text each time
/// rather than tracked.
///
/// Tracking it would mean remembering where a `#` was typed and moving
/// that offset for every edit — a second copy of the document's
/// positions, and one that is wrong the moment a remote edit lands.
/// Reading it off the text and the caret cannot go stale.
library;

/// A `#` under the caret, with where it starts and what has been typed
/// after it.
final class HashtagUnderCaret {
  const HashtagUnderCaret({required this.start, required this.token});

  /// The unit offset of the `#` itself.
  final int start;

  /// What was typed after it, which may be empty.
  final String token;
}

/// The hashtag the caret is in, or null.
///
/// `#` has to **open a word**: `a#b` and `C#` are prose, not a label,
/// which is the rule Keep's own inline picker follows. A space, a line
/// break or the caret leaving the token ends it.
HashtagUnderCaret? hashtagUnderCaret(String text, int caret) {
  if (caret < 0 || caret > text.length) {
    return null;
  }
  var start = caret;
  while (start > 0 && !_ends(text.codeUnitAt(start - 1))) {
    start -= 1;
  }
  if (start == 0 || text.codeUnitAt(start - 1) != _hash) {
    return null;
  }
  final hash = start - 1;
  if (hash > 0 && !_isSpace(text.codeUnitAt(hash - 1))) {
    return null;
  }
  return HashtagUnderCaret(start: hash, token: text.substring(start, caret));
}

const _hash = 0x23;

bool _ends(int unit) => _isSpace(unit) || unit == _hash;

bool _isSpace(int unit) =>
    unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D;
