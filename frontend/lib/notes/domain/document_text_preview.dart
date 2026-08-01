import 'package:appflowy_editor/appflowy_editor.dart';

/// Walks an AppFlowy [Document] depth-first and joins each text-bearing
/// node's plain text, for the short preview shown on a [NoteCard]. Kept
/// outside [EditorSession] since it only ever reads a [Document], typically
/// one that was deserialized without a live [EditorState].
String documentPlainTextPreview(Document document, {int maxLength = 100}) {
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
