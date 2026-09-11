import 'package:appflowy_editor/appflowy_editor.dart';

/// Whether a note has been written in: it has a title, text in its body, or
/// a blob attached to it.
///
/// **Labels, pinning and archiving are not content**, which is Keep's
/// reading and the reason a pinned, labelled note with no words in it is
/// still an empty note. One rule turns on this sentence: a note whose editor
/// created it is discarded rather than kept when that editor closes
/// (`NoteService`). An empty note *is* announced to the account -- creating
/// one marks it dirty immediately -- and the discard is what takes it back.
///
/// Whitespace does not count, in either half. A note holding one space is
/// one the user would say they never wrote.
///
/// **A photograph is content**, and it is the reason this asks three
/// questions rather than two: a note carrying one attachment and no words is
/// a note the user made on purpose
/// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
/// [hasAttachment] is a bool rather than the list, because that is the whole
/// of what is asked and the caller already has to read the count from the
/// database.
///
/// [document] is AppFlowy's `Document.toJson()`, or null for a note nobody
/// has opened.
bool holdsContent({
  required String title,
  Map<String, Object?>? document,
  bool hasAttachment = false,
}) {
  if (title.trim().isNotEmpty) return true;
  if (hasAttachment) return true;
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
