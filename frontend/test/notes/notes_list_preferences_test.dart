import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/note_sort_direction.dart';
import 'package:keepclone/notes/domain/note_sort_order.dart';
import 'package:keepclone/notes/domain/notes_list_preferences.dart';

/// Three nullable strings in, three values with defaults out. Every stored
/// form this build cannot read has to produce a usable list rather than an
/// exception: the rows are written by whichever release the user last ran.
void main() {
  test('nothing stored is manual, its own direction and two columns', () {
    final view = NotesListPreferences.fromStored();

    check(view.sortOrder).equals(NoteSortOrder.manual);
    check(view.sortDirection).equals(NoteSortOrder.manual.naturalDirection);
    check(view.columnCount).equals(2);
  });

  test('the defaults are what nothing stored reads as', () {
    check(
      NotesListPreferences.defaults,
    ).equals(NotesListPreferences.fromStored());
  });

  test('a stored order and direction come back as they were written', () {
    final view = NotesListPreferences.fromStored(
      order: NoteSortOrder.lastEdited.name,
      direction: NoteSortDirection.ascending.name,
      columnCount: '1',
    );

    check(view.sortOrder).equals(NoteSortOrder.lastEdited);
    check(view.sortDirection).equals(NoteSortDirection.ascending);
    check(view.columnCount).equals(1);
  });

  group('a value this build cannot read', () {
    test('an unknown order reads as the default', () {
      final view = NotesListPreferences.fromStored(order: 'colour');

      check(view.sortOrder).equals(NoteSortOrder.manual);
    });

    test("an unknown direction reads as the order's natural one", () {
      // Natural rather than ascending: what a direction is called differs per
      // order, and picking an order fresh already means its own direction
      // (`notes/domain/note_sort_order.dart`).
      final view = NotesListPreferences.fromStored(
        order: NoteSortOrder.dateCreated.name,
        direction: 'sideways',
      );

      check(view.sortDirection).equals(NoteSortDirection.descending);
    });

    test('a column count nothing offers reads as two', () {
      check(
        NotesListPreferences.fromStored(columnCount: '7').columnCount,
      ).equals(2);
    });

    test('a column count that is not a number reads as two', () {
      check(
        NotesListPreferences.fromStored(columnCount: 'wide').columnCount,
      ).equals(2);
    });
  });

  group('a direction only means something on a reversible order', () {
    test('manual answers with its own direction whatever was stored', () {
      // The order *is* the arrangement the user made, so there is nothing to
      // reverse and the sheet gives that row no arrow. A row left behind by
      // another order must not reach the query.
      final view = NotesListPreferences.fromStored(
        order: NoteSortOrder.manual.name,
        direction: NoteSortDirection.descending.name,
      );

      check(view.sortDirection).equals(NoteSortOrder.manual.naturalDirection);
    });

    test('every other order keeps the direction it was stored with', () {
      for (final order in NoteSortOrder.values.where((o) => o.reversible)) {
        for (final direction in NoteSortDirection.values) {
          final view = NotesListPreferences.fromStored(
            order: order.name,
            direction: direction.name,
          );

          check(
            view.sortDirection,
            because: '${order.name} $direction',
          ).equals(direction);
        }
      }
    });
  });
}
