import '../note_fixture.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/editor/input/note_text.dart';

void main() {
  group('the body is the lines joined by one newline', () {
    test('one line is its own spans run together', () {
      final note = noteOfLines([
        lineOfSpans([spanSaying('oat '), spanSaying('milk', bold: true)]),
      ]);
      check(bodyTextOf(note)).equals('oat milk');
    });

    test('two lines carry a newline between them and none after', () {
      check(bodyTextOf(noteSaying('milk\nbread'))).equals('milk\nbread');
    });

    test('an empty note is one empty line and no newline', () {
      check(bodyTextOf(noteOfLines([lineSaying('')]))).equals('');
    });

    test('a note with no lines at all is an empty body', () {
      check(bodyTextOf(noteOfLines([]))).equals('');
    });

    test('a trailing empty line keeps its newline', () {
      check(bodyTextOf(noteSaying('milk\n'))).equals('milk\n');
    });
  });

  group('the runs cover the body exactly', () {
    test('each span is a run of its own scalars', () {
      final note = noteOfLines([
        lineOfSpans([spanSaying('oat '), spanSaying('milk', bold: true)]),
      ]);
      final runs = runsOf(note);
      check(runs.map((run) => run.scalars)).deepEquals([4, 4]);
      check(runs.map((run) => run.bold)).deepEquals([false, true]);
    });

    test('the newline between two lines is a run of one scalar', () {
      final runs = runsOf(noteSaying('ab\ncd'));
      check(runs.map((run) => run.scalars)).deepEquals([2, 1, 2]);
    });

    test('the runs add up to the body in scalars', () {
      final note = noteOfLines([
        lineOfSpans([spanSaying('🥛'), spanSaying('ok', italic: true)]),
        lineSaying('two'),
      ]);
      final total = runsOf(note).fold(0, (sum, run) => sum + run.scalars);
      check(total).equals(7);
    });

    test('an empty span writes no run', () {
      final note = noteOfLines([
        lineOfSpans([spanSaying(''), spanSaying('milk')]),
      ]);
      check(runsOf(note).map((run) => run.scalars)).deepEquals([4]);
    });

    test('a newline carries the heading of the line before it', () {
      final note = noteOfLines([
        lineSaying('one', heading: Heading.one),
        lineSaying('two'),
      ]);
      final runs = runsOf(note);
      check(runs[1].scalars).equals(1);
      check(runs[1].heading).equals(Heading.one);
    });

    test('a marked span keeps all three of its marks', () {
      final note = noteOfLines([
        lineOfSpans([
          spanSaying('all', bold: true, italic: true, underline: true),
        ]),
      ]);
      final run = runsOf(note).single;
      check(run.bold).isTrue();
      check(run.italic).isTrue();
      check(run.underline).isTrue();
    });
  });

  group('a line is named by the newlines before the caret', () {
    test('an offset in the first line is line zero', () {
      check(lineAtUnits('one\ntwo', 2)).equals(0);
    });

    test('an offset just past a newline is the next line', () {
      check(lineAtUnits('one\ntwo', 4)).equals(1);
    });

    test('an offset on the newline itself is still the line before', () {
      check(lineAtUnits('one\ntwo', 3)).equals(0);
    });

    test('an offset past the text is clamped to the last line', () {
      check(lineAtUnits('one\ntwo', 99)).equals(1);
    });
  });

  group('the heading under the caret is the line it is in', () {
    test('the second line answers its own heading', () {
      final note = noteOfLines([
        lineSaying('one'),
        lineSaying('two', heading: Heading.two),
      ]);
      check(headingAtUnits(note, bodyTextOf(note), 5)).equals(Heading.two);
    });

    test('a caret past what the note has answers no heading', () {
      final note = noteOfLines([lineSaying('one', heading: Heading.one)]);
      check(headingAtUnits(note, 'one\ntwo', 5)).equals(Heading.none);
    });
  });
}
