import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/editor/input/text_delta.dart';

const _family = '\u{1F468}‍\u{1F469}‍\u{1F467}‍\u{1F466}';

void main() {
  group('one typed character is the only thing reported', () {
    test('a character at the end is an insertion of one unit', () {
      final delta = diffTexts('mil', 'milk');
      check(delta.start).equals(3);
      check(delta.removedEnd).equals(3);
      check(delta.inserted).equals('k');
    });

    test('a character in the middle moves nothing around it', () {
      final delta = diffTexts('mik', 'milk');
      check(delta.start).equals(2);
      check(delta.removedEnd).equals(2);
      check(delta.inserted).equals('l');
    });

    test('two identical texts are an empty delta', () {
      check(diffTexts('milk', 'milk').isEmpty).isTrue();
    });
  });

  group('a correction reports only the range the keyboard touched', () {
    test('teh becomes the as eh becoming he', () {
      final delta = diffTexts('teh ', 'the ');
      check(delta.start).equals(1);
      check(delta.removedEnd).equals(3);
      check(delta.inserted).equals('he');
    });

    test('a whole word replaced keeps the shared prefix out of it', () {
      final delta = diffTexts('buy bred today', 'buy bread today');
      check(delta.start).equals(7);
      check(delta.removedEnd).equals(7);
      check(delta.inserted).equals('a');
    });
  });

  group('a deletion is a range with nothing put back', () {
    test('a backspace at the end removes one unit', () {
      final delta = diffTexts('milk', 'mil');
      check(delta.start).equals(3);
      check(delta.removedEnd).equals(4);
      check(delta.inserted).equals('');
    });

    test('a selection deleted removes the whole of it', () {
      final delta = diffTexts('oat milk', 'milk');
      check(delta.start).equals(0);
      check(delta.removedEnd).equals(4);
      check(delta.inserted).equals('');
    });

    test('everything deleted leaves an empty insert over the whole text', () {
      final delta = diffTexts('milk', '');
      check(delta.start).equals(0);
      check(delta.removedEnd).equals(4);
      check(delta.inserted).equals('');
    });
  });

  group('no boundary ever splits a surrogate pair', () {
    test('an emoji typed after text is inserted whole', () {
      final delta = diffTexts('milk', 'milk🥛');
      check(delta.start).equals(4);
      check(delta.inserted).equals('🥛');
    });

    test('an emoji backspaced away is removed whole', () {
      final delta = diffTexts('milk🥛', 'milk');
      check(delta.start).equals(4);
      check(delta.removedEnd).equals(6);
      check(delta.inserted).equals('');
    });

    test('an emoji replaced by another does not keep half of it', () {
      final delta = diffTexts('a🥛b', 'a🍞b');
      check(delta.start).equals(1);
      check(delta.removedEnd).equals(3);
      check(delta.inserted).equals('🍞');
    });

    test('two emoji sharing a high surrogate part cleanly', () {
      // U+1F600 and U+1F601 are both 0xD83D plus a low half, so the
      // naive prefix walk stops between the two units of a pair.
      final delta = diffTexts('\u{1F600}', '\u{1F601}');
      check(delta.start).equals(0);
      check(delta.removedEnd).equals(2);
      check(delta.inserted).equals('\u{1F601}');
    });

    test('a ZWJ family is one stretch, joiners and all', () {
      final delta = diffTexts('hi ', 'hi $_family');
      check(delta.start).equals(3);
      check(delta.removedEnd).equals(3);
      check(delta.inserted).equals(_family);
    });

    test('a ZWJ family deleted is one stretch removed', () {
      final delta = diffTexts('hi $_family', 'hi ');
      check(delta.start).equals(3);
      check(delta.removedEnd).equals(14);
      check(delta.inserted).equals('');
    });
  });

  group('line breaks are ordinary text to the diff', () {
    test('a return typed at the end is an inserted newline', () {
      final delta = diffTexts('milk', 'milk\n');
      check(delta.inserted).equals('\n');
    });

    test('a pasted CRLF is reported as it arrived', () {
      final delta = diffTexts('', 'one\r\ntwo');
      check(delta.inserted).equals('one\r\ntwo');
    });
  });

  group('the caret settles a delta the prefix and suffix cannot', () {
    test('a repeated character is placed where the caret says', () {
      final delta = diffTexts('aaa', 'aaaa', caret: 2);
      check(delta.start).equals(1);
      check(delta.removedEnd).equals(1);
      check(delta.inserted).equals('a');
    });

    test('without a caret it stays at the end of the run', () {
      final delta = diffTexts('aaa', 'aaaa');
      check(delta.start).equals(3);
    });

    test('a repeated emoji is placed on a whole pair', () {
      final delta = diffTexts(
        '\u{1F95B}\u{1F95B}',
        '\u{1F95B}\u{1F95B}\u{1F95B}',
        caret: 4,
      );
      check(delta.start).equals(2);
      check(delta.removedEnd).equals(2);
      check(delta.inserted).equals('\u{1F95B}');
    });

    test('a repeated character deleted is taken from where the caret is', () {
      final delta = diffTexts('aaa', 'aa', caret: 1);
      check(delta.start).equals(1);
      check(delta.removedEnd).equals(2);
      check(delta.inserted).equals('');
    });

    test('a caret that does not describe the change is ignored', () {
      final delta = diffTexts('milk', 'mil', caret: 0);
      check(delta.start).equals(3);
      check(delta.removedEnd).equals(4);
    });

    test('an unambiguous insertion is unmoved by the caret', () {
      final delta = diffTexts('mil', 'milk', caret: 4);
      check(delta.start).equals(3);
      check(delta.inserted).equals('k');
    });

    test('a replacement is never moved, caret or not', () {
      final delta = diffTexts('teh ', 'the ', caret: 3);
      check(delta.start).equals(1);
      check(delta.removedEnd).equals(3);
      check(delta.inserted).equals('he');
    });
  });
}
