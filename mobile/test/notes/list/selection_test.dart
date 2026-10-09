import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/list/selection.dart';

Card _card(
  String id, {
  bool pinned = false,
  bool archived = false,
  String? colour,
}) => Card(
  id: id,
  title: id,
  preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
  pinned: pinned,
  archived: archived,
  colour: colour,
  labels: const [],
  showsCheckboxes: false,
  attachments: const [],
);

void main() {
  group('the selection', () {
    test('a first note selected is selecting', () {
      final selection = NotesSelection();

      selection.select('a');

      check(selection.isSelecting).isTrue();
      check(selection.ids).deepEquals({'a'});
    });

    test('deselecting the last note leaves the mode', () {
      final selection = NotesSelection()..select('a');

      selection.toggle('a');

      check(selection.isSelecting).isFalse();
    });

    test('a long press never deselects', () {
      final selection = NotesSelection()..select('a');

      selection.select('a');

      check(selection.ids).deepEquals({'a'});
    });

    test('a note that left the view leaves the selection', () {
      final selection = NotesSelection()
        ..select('a')
        ..select('b');

      selection.keepOnly(['b', 'c']);

      check(selection.ids).deepEquals({'b'});
    });

    test('and a selection pruned to empty ends the mode', () {
      final selection = NotesSelection()..select('a');
      var told = 0;
      selection.addListener(() => told++);

      selection.keepOnly(const []);

      check(selection.isSelecting).isFalse();
      check(told).equals(1);
    });

    test('a prune that drops nothing tells nobody', () {
      final selection = NotesSelection()..select('a');
      var told = 0;
      selection.addListener(() => told++);

      selection.keepOnly(['a', 'b']);

      check(told).equals(0);
    });

    test('holding only the refused notes replaces the rest', () {
      final selection = NotesSelection()
        ..select('a')
        ..select('b')
        ..select('c');

      selection.holdOnly(['b']);

      check(selection.ids).deepEquals({'b'});
    });

    test('a select, a toggle and a clear are each the person\'s change', () {
      final selection = NotesSelection();

      selection
        ..select('a')
        ..toggle('b')
        ..clear();

      check(selection.changesByPerson).equals(3);
    });

    test('a prune and a hold are not the person\'s change', () {
      final selection = NotesSelection()
        ..select('a')
        ..select('b');
      final before = selection.changesByPerson;

      selection
        ..keepOnly(['a'])
        ..holdOnly(['c']);

      check(selection.changesByPerson).equals(before);
    });

    test('a press that changes nothing is not counted', () {
      final selection = NotesSelection()..select('a');
      final before = selection.changesByPerson;

      selection.select('a');

      check(selection.changesByPerson).equals(before);
    });
  });

  group('the pin control', () {
    test('a mixed selection pins rather than inverting', () {
      final cards = [_card('a', pinned: true), _card('b')];

      check(everySelectedIsPinned(cards, {'a', 'b'})).isFalse();
    });

    test('an all-pinned selection unpins', () {
      final cards = [_card('a', pinned: true), _card('b', pinned: true)];

      check(everySelectedIsPinned(cards, {'a', 'b'})).isTrue();
    });

    test('a card that is not selected is not asked', () {
      final cards = [_card('a', pinned: true), _card('b')];

      check(everySelectedIsPinned(cards, {'a'})).isTrue();
    });
  });

  group('the colour the sheet ticks', () {
    test('is the one every selected card wears', () {
      final cards = [
        _card('a', colour: '#FAAFA8'),
        _card('b', colour: '#faafa8'),
        _card('c', colour: '#E2F6D3'),
      ];

      check(sharedColourOf(cards, {'a', 'b'})).equals('#FAAFA8');
    });

    test('is none when they disagree', () {
      final cards = [_card('a', colour: '#FAAFA8'), _card('b')];

      check(sharedColourOf(cards, {'a', 'b'})).isNull();
    });
  });
}
