import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/list_marker.dart';

/// What a list marker is, over strings and nothing else — no document, no
/// editor, no caret. `marker_typing_test.dart` is where any of it is written
/// into a note.
void main() {
  group('what a line is marked with', () {
    test('a bullet, a dash and a number are all markers', () {
      check(ListMarker.of('• milk')?.text).equals('• ');
      check(ListMarker.of('- milk')?.text).equals('- ');
      check(ListMarker.of('1. milk')?.text).equals('1. ');
    });

    test('and a line that starts with anything else is not marked', () {
      for (final line in ['milk', '', '*milk', '•milk', '-milk', '1.milk']) {
        check(ListMarker.of(line), because: line).isNull();
      }
    });

    test('the space after the glyph is part of the marker', () {
      // What the reader sees between the marker and the words, and what an
      // Enter has to write to make the next line read the same.
      check(ListMarker.of('- ')?.text).equals('- ');
      check(ListMarker.of('-')).isNull();
      check(ListMarker.of('1.')).isNull();
    });

    test('a marker is read off the line, not rebuilt from its number', () {
      // A line typed `007. ` carries five characters, and a rewrite that
      // replaced three of them would leave `7. 7. `.
      final marker = ListMarker.of('007. milk');

      check(marker?.text).equals('007. ');
      check(marker?.number).equals(7);
    });

    test('only a number counts; a bullet and a dash count nothing', () {
      check(ListMarker.of('12. milk')?.number).equals(12);
      check(ListMarker.of('• milk')?.number).isNull();
      check(ListMarker.of('- milk')?.number).isNull();
    });
  });

  group('what transforms', () {
    test('an asterisk at the start of a line, and only that', () {
      // Keep transforms on the space and the line reads `• ` from then on.
      check(ListMarker.transforms('*')).isTrue();
    });

    test('a dash and a number stay exactly as they were typed', () {
      check(ListMarker.transforms('-')).isFalse();
      check(ListMarker.transforms('1.')).isFalse();
    });

    test('and an asterisk after a word is a star, not a list', () {
      check(ListMarker.transforms('a*')).isFalse();
      check(ListMarker.transforms('**')).isFalse();
    });
  });

  group('the marker after one', () {
    test('a bullet is followed by a bullet, and a dash by a dash', () {
      check(ListMarker.bullet.next.text).equals('• ');
      check(ListMarker.dash.next.text).equals('- ');
    });

    test('and a number by the next number', () {
      check(ListMarker.numbered(2).next.text).equals('3. ');
      check(ListMarker.numbered(9).next.text).equals('10. ');
    });

    test('a shift back is the same rule counted the other way', () {
      check(ListMarker.numbered(3).shiftedBy(-1).text).equals('2. ');
      check(ListMarker.bullet.shiftedBy(-1).text).equals('• ');
    });
  });

  group('the run a renumber walks', () {
    test('every consecutive numbered line below the edit', () {
      final run = ListMarker.numberedRunIn(['2. two', '3. three', '4. four']);

      check(run.map((marker) => marker.text)) //
          .deepEquals(['2. ', '3. ', '4. ']);
    });

    test('and it stops at the first line carrying no number', () {
      final run = ListMarker.numberedRunIn([
        '2. two',
        'a sentence',
        '3. three',
      ]);

      check(run.map((marker) => marker.text)).deepEquals(['2. ']);
    });

    test('a bulleted line ends it too: only numbers shift', () {
      final run = ListMarker.numberedRunIn(['• milk', '2. two']);

      check(run).isEmpty();
    });

    test('and a line with no text at all ends it', () {
      check(ListMarker.numberedRunIn(['', '2. two'])).isEmpty();
    });
  });
}
