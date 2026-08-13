import 'package:appflowy_editor/appflowy_editor.dart';

/// The `#label` a caret is in the middle of writing.
///
/// Offsets are into the text of the one paragraph the caret is in; nothing
/// about this rule knows about documents, nodes or widgets, which is what
/// lets it be checked directly.
class LabelHashtag {
  const LabelHashtag({required this.start, required this.query});

  /// Where the `#` itself sits.
  final int start;

  /// What was typed between the `#` and the caret. Empty right after the `#`,
  /// and never contains whitespace.
  final String query;

  /// One past the last character of [query] -- where the caret was.
  int get end => start + 1 + query.length;

  /// The text this hashtag is, as it stands in the paragraph.
  String get text => '#$query';
}

/// A [LabelHashtag] and the node it was found in.
///
/// The two travel together because a picker outlives the frame that opened
/// it: by the time a row is tapped the caret may have moved, so completing
/// the hashtag means completing *the one the card was describing*, not
/// whatever the caret is in now.
class LocatedHashtag {
  const LocatedHashtag({required this.path, required this.hashtag});

  final Path path;
  final LabelHashtag hashtag;
}

/// The hashtag being written at [caret] in [text], or null when there is
/// none.
///
/// A hashtag runs from a `#` to the caret with no whitespace in between, and
/// **the `#` has to open a word**: at the start of the text, or straight
/// after whitespace. That single rule is what keeps `C#` and `a#b` from
/// opening a label picker over ordinary prose -- and it is why a second `#`
/// does not start one either, since `#` is not whitespace.
///
/// Text *after* the caret is not looked at, so a caret parked inside an
/// already-written `#labelling` reports the `#labe` behind it. That is
/// deliberate: what the user has typed is what they are choosing from.
LabelHashtag? labelHashtagAt(String text, int caret) {
  if (caret < 0 || caret > text.length) return null;

  for (var index = caret - 1; index >= 0; index--) {
    final character = text[index];
    if (_isWhitespace(character)) return null;
    if (character != '#') continue;
    if (index > 0 && !_isWhitespace(text[index - 1])) return null;
    return LabelHashtag(start: index, query: text.substring(index + 1, caret));
  }
  return null;
}

/// The hashtag [editorState]'s caret is writing, or null when it is not.
///
/// Null for a selection spanning anything, because a range is not a caret,
/// and null in a node with no text of its own.
LocatedHashtag? hashtagUnderCaret(EditorState editorState) {
  final selection = editorState.selection;
  if (selection == null || !selection.isCollapsed) return null;
  final text = editorState
      .getNodeAtPath(selection.end.path)
      ?.delta
      ?.toPlainText();
  if (text == null) return null;
  final hashtag = labelHashtagAt(text, selection.end.offset);
  if (hashtag == null) return null;
  return LocatedHashtag(path: selection.end.path, hashtag: hashtag);
}

bool _isWhitespace(String character) => character.trim().isEmpty;
