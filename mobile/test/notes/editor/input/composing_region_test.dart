import 'package:checks/checks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/editor/input/composing_region.dart';

const _wond = TextRange(start: 0, end: 4);

void main() {
  group('a region is carried where its characters still stand', () {
    test('an edit before the word shifts it by what landed', () {
      final carried = carriedRegion(
        const TextRange(start: 4, end: 8),
        before: 'the Wond',
        after: 'the REMOTE Wond',
      );
      check(carried).equals(const TextRange(start: 11, end: 15));
    });

    test('a deletion before the word shifts it back', () {
      final carried = carriedRegion(
        const TextRange(start: 4, end: 8),
        before: 'the Wond',
        after: 'Wond',
      );
      check(carried).equals(_wond);
    });

    test('an edit after the word leaves it as it was', () {
      final carried = carriedRegion(
        _wond,
        before: 'Wond and more',
        after: 'Wond, REMOTE and more',
      );
      check(carried).equals(_wond);
    });

    test('a word landing after a space leaves it', () {
      final carried = carriedRegion(_wond, before: 'Wond', after: 'Wond tail');
      check(carried).equals(_wond);
    });

    test('a word landing before a space shifts it', () {
      final carried = carriedRegion(
        _wond,
        before: 'Wond',
        after: 'REMOTE Wond',
      );
      check(carried).equals(const TextRange(start: 7, end: 11));
    });

    test('the same text leaves it', () {
      final carried = carriedRegion(_wond, before: 'Wond', after: 'Wond');
      check(carried).equals(_wond);
    });
  });

  group('a region the change reaches into is cleared', () {
    test('an edit inside the word clears it', () {
      final carried = carriedRegion(_wond, before: 'Wond', after: 'Wand');
      check(carried).equals(TextRange.empty);
    });

    test('the word rewritten clears it', () {
      final carried = carriedRegion(
        const TextRange(start: 4, end: 8),
        before: 'the Wond end',
        after: 'the World end',
      );
      check(carried).equals(TextRange.empty);
    });

    test('letters landing right after the word are part of it', () {
      final carried = carriedRegion(_wond, before: 'Wond', after: 'Wonder');
      check(carried).equals(TextRange.empty);
    });

    test('a letter landing right before the word is part of it', () {
      final carried = carriedRegion(_wond, before: 'Wond', after: 'xWond');
      check(carried).equals(TextRange.empty);
    });

    test('a space deleted after the word joins the next word onto it', () {
      final carried = carriedRegion(
        _wond,
        before: 'Wond tail',
        after: 'Wondtail',
      );
      check(carried).equals(TextRange.empty);
    });

    test('a space deleted before the word joins it onto the one before', () {
      final carried = carriedRegion(
        const TextRange(start: 5, end: 9),
        before: 'head Wond',
        after: 'headWond',
      );
      check(carried).equals(TextRange.empty);
    });

    test('edits on both sides of the word clear it', () {
      final carried = carriedRegion(
        _wond,
        before: 'Wond',
        after: 'REMOTE Wond tail',
      );
      check(carried).equals(TextRange.empty);
    });

    test('the word deleted clears it', () {
      final carried = carriedRegion(_wond, before: 'Wond', after: '');
      check(carried).equals(TextRange.empty);
    });

    test('no region stays none', () {
      final carried = carriedRegion(
        TextRange.empty,
        before: 'Wond',
        after: 'REMOTE Wond',
      );
      check(carried).equals(TextRange.empty);
    });
  });

  test('a carried region always names the characters it named, over '
      'every edit of every short text', () {
    final texts = _everyText(alphabet: 'ab', longest: 4);
    for (final before in texts) {
      for (final after in texts) {
        for (final region in _regionsOf(before)) {
          final carried = carriedRegion(region, before: before, after: after);
          if (carried.isValid) {
            check(
              because: '$region of "$before" carried into "$after"',
              carried.textInside(after),
            ).equals(region.textInside(before));
          }
        }
      }
    }
  });

  group('a row is carried through the body, on its own line', () {
    test('an edit in a row above leaves the region', () {
      final carried = carriedRowRegion(
        const TextRange(start: 0, end: 3),
        before: 'milk\noat',
        after: 'soy milk\noat',
        line: 1,
      );
      check(carried).equals(const TextRange(start: 0, end: 3));
    });

    test('an edit before the word in its own row shifts it', () {
      final carried = carriedRowRegion(
        const TextRange(start: 0, end: 3),
        before: 'milk\noat',
        after: 'milk\nsoy oat',
        line: 1,
      );
      check(carried).equals(const TextRange(start: 4, end: 7));
    });

    test('a removed line above the row clears it', () {
      final carried = carriedRowRegion(
        const TextRange(start: 0, end: 3),
        before: 'milk\noat\noat',
        after: 'oat\noat',
        line: 1,
      );
      check(carried).equals(TextRange.empty);
    });

    test('an added line above the row clears it', () {
      final carried = carriedRowRegion(
        const TextRange(start: 0, end: 3),
        before: 'milk\noat',
        after: 'tea\nmilk\noat',
        line: 1,
      );
      check(carried).equals(TextRange.empty);
    });
  });

  group('a caret follows the change', () {
    test('before the change it stays', () {
      check(carriedOffset(2, before: 'Wond', after: 'Wond!')).equals(2);
    });

    test('after the change it moves with the text', () {
      check(carriedOffset(4, before: 'Wond', after: 'REMOTE Wond')).equals(11);
    });

    test('inside the change it lands at the end of what was put there', () {
      check(carriedOffset(2, before: 'Wond', after: 'Wxyzd')).equals(4);
    });
  });
}

List<String> _everyText({required String alphabet, required int longest}) {
  var texts = [''];
  final all = [''];
  for (var length = 1; length <= longest; length++) {
    texts = [
      for (final text in texts)
        for (final letter in alphabet.split('')) text + letter,
    ];
    all.addAll(texts);
  }
  return all;
}

Iterable<TextRange> _regionsOf(String text) sync* {
  for (var start = 0; start < text.length; start++) {
    for (var end = start + 1; end <= text.length; end++) {
      yield TextRange(start: start, end: end);
    }
  }
}
