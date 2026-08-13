import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/label_hashtag.dart';

/// When typing opens a label picker, and when it must not.
///
/// The whole of the picker's open / filter / close behaviour is this one
/// function asked again after every keystroke, so the edges here are the
/// edges the user meets: a `#` in the middle of prose, a space ending the
/// hashtag, a caret parked somewhere it was not typed.
void main() {
  group('a hashtag opens a word, or it is not one', () {
    test('at the very start of a paragraph', () {
      final hashtag = labelHashtagAt('#work', 5);

      check(hashtag).isNotNull()
        ..has((h) => h.start, 'start').equals(0)
        ..has((h) => h.query, 'query').equals('work');
    });

    test('straight after a space', () {
      final hashtag = labelHashtagAt('buy milk #sho', 13);

      check(hashtag).isNotNull()
        ..has((h) => h.start, 'start').equals(9)
        ..has((h) => h.query, 'query').equals('sho');
    });

    test('but not mid-word, so C# stays a language', () {
      check(labelHashtagAt('I write C#', 10)).isNull();
    });

    test('and not after any other non-space, so a#b is just text', () {
      check(labelHashtagAt('a#b', 3)).isNull();
    });

    test('and a second # does not start one either', () {
      // `#` is not whitespace, so the inner one fails the same rule that
      // stops `a#b` -- no separate case needed for it.
      check(labelHashtagAt('##a', 3)).isNull();
    });
  });

  group('what closes it', () {
    test('a space ends the hashtag', () {
      check(labelHashtagAt('#work ', 6)).isNull();
    });

    test('so does a newline', () {
      check(labelHashtagAt('#work\n', 6)).isNull();
    });

    test('text with no # in it at all', () {
      check(labelHashtagAt('just a note', 11)).isNull();
    });

    test('a caret before the # rather than after it', () {
      check(labelHashtagAt('#work', 0)).isNull();
    });
  });

  test('the bare # asks with an empty query', () {
    final hashtag = labelHashtagAt('#', 1);

    check(hashtag).isNotNull()
      ..has((h) => h.start, 'start').equals(0)
      ..has((h) => h.query, 'query').equals('');
  });

  test('only what is behind the caret counts', () {
    // A caret parked inside an already-written word offers what the user
    // has typed up to it, not the whole token.
    final hashtag = labelHashtagAt('#labelling', 5);

    check(hashtag).isNotNull()
      ..has((h) => h.query, 'query').equals('labe')
      ..has((h) => h.end, 'end').equals(5)
      ..has((h) => h.text, 'text').equals('#labe');
  });

  test('a caret outside the text is nothing at all', () {
    check(labelHashtagAt('#work', 99)).isNull();
    check(labelHashtagAt('#work', -1)).isNull();
  });
}
