import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/editor/input/scalar_offsets.dart';

/// A ZWJ family: four people joined by three zero-width joiners. Seven
/// scalars, eleven units — the sequence a phone's emoji picker inserts.
const _family = '\u{1F468}‍\u{1F469}‍\u{1F467}‍\u{1F466}';

/// A flag: two regional indicators. Two scalars, four units.
const _flag = '\u{1F1EF}\u{1F1F5}';

/// `e` with a combining acute. Two scalars, two units, one grapheme.
const _combining = 'é';

void main() {
  group('scalars and units are counted apart', () {
    test('plain text counts the same in both', () {
      check(scalarLength('milk')).equals(4);
      check(unitsBefore('milk', 3)).equals(3);
      check(scalarsBefore('milk', 3)).equals(3);
    });

    test('an emoji is one scalar and two units', () {
      check(scalarLength('🥛')).equals(1);
      check('🥛'.length).equals(2);
      check(unitsBefore('a🥛b', 2)).equals(3);
      check(scalarsBefore('a🥛b', 3)).equals(2);
    });

    test('a flag is two scalars and four units', () {
      check(scalarLength(_flag)).equals(2);
      check(_flag.length).equals(4);
      check(unitsBefore(_flag, 1)).equals(2);
    });

    test('a ZWJ family is seven scalars and eleven units', () {
      check(scalarLength(_family)).equals(7);
      check(_family.length).equals(11);
      check(unitsBefore(_family, 7)).equals(11);
    });

    test('a combining mark is a scalar of its own', () {
      check(scalarLength(_combining)).equals(2);
      check(unitsBefore(_combining, 2)).equals(2);
    });

    test('a CRLF is two scalars, one for each half', () {
      check(scalarLength('a\r\nb')).equals(4);
      check(scalarsBefore('a\r\nb', 3)).equals(3);
    });
  });

  group('a unit inside a surrogate pair names the whole pair', () {
    test('the low half counts the scalar it belongs to', () {
      check(scalarsBefore('a🥛b', 2)).equals(2);
    });

    test('the low half is recognised as one', () {
      check(isLowSurrogateAt('a🥛b', 2)).isTrue();
      check(isLowSurrogateAt('a🥛b', 1)).isFalse();
    });

    test('a pair is walked over as one step', () {
      check(unitsAt('🥛', 0)).equals(2);
      check(unitsAt('milk', 0)).equals(1);
    });
  });

  group('an offset past the text is clamped rather than thrown on', () {
    test('more scalars than the text has answers its length', () {
      check(unitsBefore('milk', 99)).equals(4);
    });

    test('more units than the text has answers its scalars', () {
      check(scalarsBefore('a🥛', 99)).equals(2);
    });

    test('an empty text has no positions but zero', () {
      check(scalarLength('')).equals(0);
      check(unitsBefore('', 3)).equals(0);
    });
  });

  test('a lone high surrogate is stepped over without running off the end', () {
    check(unitsAt('\uD83E', 0)).equals(1);
    check(scalarLength('\uD83E')).equals(1);
  });
}
