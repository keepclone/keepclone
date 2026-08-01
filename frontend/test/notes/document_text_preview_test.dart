import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/document_text_preview.dart';

void main() {
  test('joins plain text across multiple paragraph nodes', () {
    final document = Document(
      root: Node(
        type: 'page',
        children: [
          paragraphNode(text: 'Hello'),
          paragraphNode(text: 'world'),
        ],
      ),
    );

    check(documentPlainTextPreview(document)).equals('Hello world');
  });

  test('truncates and adds an ellipsis past maxLength', () {
    final document = Document(
      root: Node(
        type: 'page',
        children: [paragraphNode(text: 'a' * 150)],
      ),
    );

    final preview = documentPlainTextPreview(document, maxLength: 100);

    check(preview.length).equals(101); // 100 chars + ellipsis
    check(preview.endsWith('…')).isTrue();
  });

  test('empty document produces an empty preview', () {
    final document = Document.blank(withInitialText: false);
    check(documentPlainTextPreview(document)).isEmpty();
  });
}
