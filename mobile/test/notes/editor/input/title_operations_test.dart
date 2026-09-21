import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/editor/input/text_delta.dart';
import 'package:keepclone/notes/editor/input/title_operations.dart';

List<Operation> operationsFrom(String before, String after) =>
    titleOperations(diffTexts(before, after), before: before);

void main() {
  group('the title takes a delete and an insert and nothing else', () {
    test('a typed character is an insert at a scalar offset', () {
      check(
        operationsFrom('Sho', 'Shop'),
      ).deepEquals([const Operation.titleInsert(at: 3, text: 'p')]);
    });

    test('a backspace is a one-scalar delete, not a backspace', () {
      check(
        operationsFrom('Shop', 'Sho'),
      ).deepEquals([const Operation.titleDelete(at: 3, end: 4)]);
    });

    test('a correction is a delete and then an insert', () {
      check(operationsFrom('Shpo', 'Shop')).deepEquals([
        const Operation.titleDelete(at: 2, end: 4),
        const Operation.titleInsert(at: 2, text: 'op'),
      ]);
    });

    test('clearing the title deletes the whole of it', () {
      check(
        operationsFrom('Shop', ''),
      ).deepEquals([const Operation.titleDelete(at: 0, end: 4)]);
    });

    test('an emoji in the title is counted in scalars', () {
      check(
        operationsFrom('🥛', '🥛s'),
      ).deepEquals([const Operation.titleInsert(at: 1, text: 's')]);
    });

    test('nothing changed sends nothing', () {
      check(operationsFrom('Shop', 'Shop')).isEmpty();
    });

    test('a pasted line break is still one insert, not a split', () {
      check(
        operationsFrom('', 'one\ntwo'),
      ).deepEquals([const Operation.titleInsert(at: 0, text: 'one\ntwo')]);
    });
  });

  group('a title insert the core will rewrite is recognised before it', () {
    test('a newline is folded, so the insert is rewritten', () {
      check(titleInsertIsRewritten('one\ntwo')).isTrue();
    });

    test('a carriage return is folded too', () {
      check(titleInsertIsRewritten('one\rtwo')).isTrue();
      check(titleInsertIsRewritten('one\r\ntwo')).isTrue();
    });

    test('ordinary text is left alone', () {
      check(titleInsertIsRewritten('Shopping list')).isFalse();
    });
  });
}
