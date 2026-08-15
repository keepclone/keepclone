import 'package:appflowy_editor/appflowy_editor.dart';

/// Walks an AppFlowy [Document] depth-first and joins each text-bearing
/// node's plain text, for the preview stored beside the document and shown
/// on a [NoteCard]. Kept outside [EditorSession] since it only ever reads a
/// [Document], typically one that was deserialized without a live
/// [EditorState].
///
/// [maxLength] is a **storage** bound, not the visible one. What the user
/// sees is the card's ten wrapped lines; this only has to hold enough text
/// to fill them at the widest column this app renders. At `bodyMedium` — 14
/// logical pixels, so roughly seven per character — ten lines of a
/// single-column card on a maximised desktop window come to about 2700
/// characters, and 3000 covers that with room left over.
///
/// The trailing `…` marks that text was dropped, so a card can say "there is
/// more" whether the text ran out of lines or ran out of column.
String documentPlainTextPreview(Document document, {int maxLength = 3000}) {
  final buffer = StringBuffer();
  _appendPlainText(document.root, buffer);
  final text = buffer.toString().trim();
  if (text.length <= maxLength) return text;
  return '${text.substring(0, maxLength).trimRight()}…';
}

void _appendPlainText(Node node, StringBuffer buffer) {
  final delta = node.delta;
  if (delta != null) {
    final text = delta.toPlainText();
    if (text.isNotEmpty) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write(text);
    }
  }
  for (final child in node.children) {
    _appendPlainText(child, buffer);
  }
}
