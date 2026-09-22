import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/editor/input/line_starts.dart';

void main() {
  group('a line starts one past the newline before it', () {
    test('the first line starts at 0', () {
      check(lineStartUnits('milk\nbread', 0)).equals(0);
    });

    test('the second starts after the first and its newline', () {
      check(lineStartUnits('milk\nbread', 1)).equals(5);
    });

    test('an empty line between two still counts', () {
      check(lineStartUnits('milk\n\nbread', 2)).equals(6);
    });

    test('a line past the last clamps to the body length', () {
      check(lineStartUnits('milk', 3)).equals(4);
    });
  });

  group('the start in scalars is what an operation adds', () {
    test('an emoji before the line counts once, not twice', () {
      const body = '🥛 milk\nbread';
      check(lineStartUnits(body, 1)).equals(8);
      check(lineStartScalars(body, 1)).equals(7);
    });

    test('with nothing above, both counts are 0', () {
      check(lineStartScalars('🥛', 0)).equals(0);
    });
  });

  group('an offset of the body is placed on its line', () {
    test('an offset inside the second line', () {
      check(lineAndOffsetAt('milk\nbread', 7)).equals((line: 1, units: 2));
    });

    test('the offset right after a newline is that line at 0', () {
      check(lineAndOffsetAt('milk\nbread', 5)).equals((line: 1, units: 0));
    });

    test('the end of a line is that line, not the next', () {
      check(lineAndOffsetAt('milk\nbread', 4)).equals((line: 0, units: 4));
    });

    test('past the body it is the end of the last line', () {
      check(lineAndOffsetAt('milk\nbread', 99)).equals((line: 1, units: 5));
    });
  });
}
