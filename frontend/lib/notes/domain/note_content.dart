import 'package:appflowy_editor/appflowy_editor.dart';

/// Whether a note has been written in: it has a title, or text in its body.
///
/// **Labels, pinning and archiving are not content**, which is Keep's
/// reading and the reason a pinned, labelled note with no words in it is
/// still an empty note. Two rules turn on this one sentence: an empty note
/// is never announced to the account (`NoteService`), and one whose editor
/// created it is discarded rather than kept when that editor closes.
///
/// Whitespace does not count, in either half. A note holding one space is
/// one the user would say they never wrote.
///
/// [document] is AppFlowy's `Document.toJson()`, or null for a note nobody
/// has opened.
bool holdsContent({required String title, Map<String, Object?>? document}) {
  if (title.trim().isNotEmpty) return true;
  if (document == null) return false;
  final content = Document.fromJson(Map<String, Object>.from(document));
  return _holdsText(content.root);
}

/// Whether [node] or anything under it carries text.
///
/// The whole tree, because a blank document is not only the one AppFlowy
/// seeds: a body typed into and then emptied keeps whatever block structure
/// the user left behind, and every one of those nodes is empty.
bool _holdsText(Node node) {
  final text = node.delta?.toPlainText().trim() ?? '';
  if (text.isNotEmpty) return true;
  return node.children.any(_holdsText);
}
