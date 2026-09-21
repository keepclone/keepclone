import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/editor/input/body_operations.dart';
import 'package:keepclone/notes/editor/input/text_delta.dart';

/// The operations the body sends for a value the platform reported.
List<Operation> operationsFrom(
  String before,
  String after, {
  bool caretCollapsedAtStart = false,
}) => bodyOperations(
  diffTexts(before, after),
  before: before,
  caretCollapsedAtStart: caretCollapsedAtStart,
);

void main() {
  group('typing reaches the core as an insert at a scalar offset', () {
    test('a character at the end is inserted where the text ends', () {
      check(
        operationsFrom('mil', 'milk'),
      ).deepEquals([const Operation.insertText(at: 3, text: 'k')]);
    });

    test('an offset past an emoji is counted in scalars, not units', () {
      check(
        operationsFrom('a🥛', 'a🥛b'),
      ).deepEquals([const Operation.insertText(at: 2, text: 'b')]);
    });

    test('nothing changed sends nothing', () {
      check(operationsFrom('milk', 'milk')).isEmpty();
    });
  });

  group('a removal is a backspace or a range, never both', () {
    test('one scalar under a collapsed caret is a backspace', () {
      check(
        operationsFrom('milk', 'mil', caretCollapsedAtStart: true),
      ).deepEquals([const Operation.backspace(caret: 4)]);
    });

    test('one emoji under a collapsed caret is a backspace of one scalar', () {
      check(
        operationsFrom('a🥛', 'a', caretCollapsedAtStart: true),
      ).deepEquals([const Operation.backspace(caret: 2)]);
    });

    test('a removed selection is a range delete', () {
      check(
        operationsFrom('oat milk', 'milk'),
      ).deepEquals([const Operation.deleteText(at: 0, end: 4)]);
    });

    test('one scalar with the caret elsewhere is a range delete', () {
      check(
        operationsFrom('milk', 'mil'),
      ).deepEquals([const Operation.deleteText(at: 3, end: 4)]);
    });
  });

  group('a replacement is a delete and then an insert', () {
    test('teh becomes the as eh deleted and he inserted', () {
      check(operationsFrom('teh ', 'the ')).deepEquals([
        const Operation.deleteText(at: 1, end: 3),
        const Operation.insertText(at: 1, text: 'he'),
      ]);
    });

    test('a replacement under a collapsed caret is still not a backspace', () {
      check(
        operationsFrom('a🥛b', 'a🍞b', caretCollapsedAtStart: true),
      ).deepEquals([
        const Operation.deleteText(at: 1, end: 2),
        const Operation.insertText(at: 1, text: '🍞'),
      ]);
    });
  });

  group('a return is a split, never an inserted newline', () {
    test('a return at the end splits the line', () {
      check(
        operationsFrom('milk', 'milk\n'),
      ).deepEquals([const Operation.splitLine(at: 4)]);
    });

    test('a return in the middle splits where the caret was', () {
      check(
        operationsFrom('oatmilk', 'oat\nmilk'),
      ).deepEquals([const Operation.splitLine(at: 3)]);
    });

    test('a pasted block splits between its lines and counts the split', () {
      check(operationsFrom('', 'one\ntwo')).deepEquals([
        const Operation.insertText(at: 0, text: 'one'),
        const Operation.splitLine(at: 3),
        const Operation.insertText(at: 4, text: 'two'),
      ]);
    });

    test('a paste ending in a return leaves the split last', () {
      check(operationsFrom('', 'one\n')).deepEquals([
        const Operation.insertText(at: 0, text: 'one'),
        const Operation.splitLine(at: 3),
      ]);
    });

    test('two returns in a row are two splits one scalar apart', () {
      check(operationsFrom('', '\n\n')).deepEquals([
        const Operation.splitLine(at: 0),
        const Operation.splitLine(at: 1),
      ]);
    });
  });

  test('a paste over a selection deletes first and inserts at the start', () {
    check(operationsFrom('oat milk', 'soy milk')).deepEquals([
      const Operation.deleteText(at: 0, end: 3),
      const Operation.insertText(at: 0, text: 'soy'),
    ]);
  });

  test('a paste after an emoji line break is placed in scalars', () {
    check(
      operationsFrom('🥛\nmilk', '🥛\nmilkk'),
    ).deepEquals([const Operation.insertText(at: 6, text: 'k')]);
  });

  group('a line start is added to every offset the operations carry', () {
    test('a base of zero is what the body itself sends', () {
      check(
        bodyOperations(
          diffTexts('mil', 'milk'),
          before: 'mil',
          caretCollapsedAtStart: false,
        ),
      ).deepEquals([const Operation.insertText(at: 3, text: 'k')]);
    });

    test("a line's start moves an insert into the body's offsets", () {
      check(
        bodyOperations(
          diffTexts('mil', 'milk'),
          before: 'mil',
          caretCollapsedAtStart: false,
          baseScalars: 10,
        ),
      ).deepEquals([const Operation.insertText(at: 13, text: 'k')]);
    });

    test("a line's start moves a range delete at both ends", () {
      check(
        bodyOperations(
          diffTexts('oat milk', 'milk'),
          before: 'oat milk',
          caretCollapsedAtStart: false,
          baseScalars: 10,
        ),
      ).deepEquals([const Operation.deleteText(at: 10, end: 14)]);
    });

    test("a line's start moves a backspace's caret", () {
      check(
        bodyOperations(
          diffTexts('milk', 'mil'),
          before: 'milk',
          caretCollapsedAtStart: true,
          baseScalars: 10,
        ),
      ).deepEquals([const Operation.backspace(caret: 14)]);
    });

    test("a line's start moves a split and what follows it", () {
      check(
        bodyOperations(
          diffTexts('', 'one\ntwo'),
          before: '',
          caretCollapsedAtStart: false,
          baseScalars: 10,
        ),
      ).deepEquals([
        const Operation.insertText(at: 10, text: 'one'),
        const Operation.splitLine(at: 13),
        const Operation.insertText(at: 14, text: 'two'),
      ]);
    });
  });

  group('a removal after the caret is a forward delete', () {
    test('the caret staying where the deletion began is a forward delete', () {
      check(
        bodyOperations(
          diffTexts('abc', 'ac', caret: 1),
          before: 'abc',
          caretCollapsedAtStart: true,
          caretWasAt: 1,
        ),
      ).deepEquals([const Operation.deleteForward(caret: 1)]);
    });

    test('the caret coming back over the character is a backspace', () {
      check(
        bodyOperations(
          diffTexts('abc', 'ac', caret: 1),
          before: 'abc',
          caretCollapsedAtStart: true,
          caretWasAt: 2,
        ),
      ).deepEquals([const Operation.backspace(caret: 2)]);
    });

    test('an unknown earlier caret is read as a backspace', () {
      check(
        bodyOperations(
          diffTexts('abc', 'ac', caret: 1),
          before: 'abc',
          caretCollapsedAtStart: true,
        ),
      ).deepEquals([const Operation.backspace(caret: 2)]);
    });
  });
}
