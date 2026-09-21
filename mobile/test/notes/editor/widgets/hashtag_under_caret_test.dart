import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/editor/widgets/hashtag_under_caret.dart';

void main() {
  group('a hash that opens a word is a label being typed', () {
    test('a hash at the start of the body opens one', () {
      final found = hashtagUnderCaret('#work', 5);
      check(found).isNotNull();
      check(found!.start).equals(0);
      check(found.token).equals('work');
    });

    test('a hash after a space opens one', () {
      final found = hashtagUnderCaret('buy milk #shop', 14);
      check(found!.start).equals(9);
      check(found.token).equals('shop');
    });

    test('a hash after a line break opens one', () {
      final found = hashtagUnderCaret('milk\n#shop', 10);
      check(found!.start).equals(5);
      check(found.token).equals('shop');
    });

    test('a hash with nothing typed after it still opens one', () {
      final found = hashtagUnderCaret('buy #', 5);
      check(found!.token).equals('');
    });
  });

  group('a hash inside a word is prose', () {
    test('a hash with a letter before it is not a label', () {
      check(hashtagUnderCaret('a#b', 3)).isNull();
    });

    test('C sharp is not a label', () {
      check(hashtagUnderCaret('C#', 2)).isNull();
    });
  });

  group('what closes the token', () {
    test('a space after the token closes it', () {
      check(hashtagUnderCaret('#work ', 6)).isNull();
    });

    test('text with no hash in it has none', () {
      check(hashtagUnderCaret('buy milk', 8)).isNull();
    });

    test('the caret before the hash is not inside it', () {
      check(hashtagUnderCaret('#work', 0)).isNull();
    });

    test('a caret past the text answers nothing', () {
      check(hashtagUnderCaret('#work', 99)).isNull();
    });

    test('no caret at all answers nothing', () {
      check(hashtagUnderCaret('#work', -1)).isNull();
    });
  });

  test('the caret inside the token reads only what is before it', () {
    final found = hashtagUnderCaret('#workout', 5);
    check(found!.token).equals('work');
  });
}
