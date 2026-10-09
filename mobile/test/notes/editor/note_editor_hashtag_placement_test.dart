import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/widgets/editor_bottom_bar.dart';
import 'package:keepclone/notes/editor/widgets/inline_label_picker.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import 'answered_caret.dart';
import 'note_fixture.dart';

/// Where the `#` picker stands. What it offers and what a tap on it
/// does are `note_editor_hashtag_test.dart`'s.
void main() {
  group('in a text note', () {
    testWidgets('the picker opens under the line being typed, starting '
        'at its #, not under the whole text', (tester) async {
      final account = _Account(body: _lines(30, 'milk ', at: 10));
      await _pump(tester, account);

      await _typeInTheBody(tester, account, _lines(30, 'milk #la', at: 10));

      final typed = _typedAt(account.body, '#la');
      final line = _caretLine(tester, _body, typed.caret);
      final picker = _picker(tester);
      check(picker.top).isCloseTo(line.bottom + _gap, 0.5);
      check(
        picker.left,
      ).isCloseTo(_caretLine(tester, _body, typed.hash).left, 0.5);
      check(picker.top).isLessThan(tester.getRect(_body).bottom - 200);
    });

    testWidgets('the picker stands still while the word grows, and moves '
        'down with it, in the same frame, when it wraps', (tester) async {
      const below = '\nline two\nline three';
      final account = _Account(body: 'milk $below');
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'aaaa bbbb cccc #la$below');
      final first = _picker(tester);
      final firstLine = _caretLine(tester, _body, 15);

      await _typeInTheBody(tester, account, 'aaaa bbbb cccc #lab$below');
      final grown = _picker(tester);
      _typeOneFrame(tester, account, 'aaaa bbbb cccc #labelxxxxx$below');
      await tester.pump();

      final wrapped = _picker(tester);
      final hash = _caretLine(tester, _body, 15);
      check(hash.top).isGreaterThan(firstLine.top);
      check(first.top).isCloseTo(firstLine.bottom + _gap, 0.5);
      check(grown).equals(first);
      check(wrapped.top).isCloseTo(hash.bottom + _gap, 0.5);
      check(wrapped.left).isCloseTo(hash.left, 0.5);
    });

    testWidgets('lines another device adds above move the picker down with '
        'the line', (tester) async {
      final account = _Account(body: _lines(12, 'milk ', at: 4));
      await _pump(tester, account);
      await _typeInTheBody(tester, account, _lines(12, 'milk #la', at: 4));
      final typed = _typedAt(account.body, '#la');
      final before = _caretLine(tester, _body, typed.caret);

      account.editElsewhere('one\ntwo\n${account.body}');
      await tester.pumpAndSettle();

      final caret = _typedAt(account.body, '#la').caret;
      final line = _caretLine(tester, _body, caret);
      check(_bodyText(tester)).equals(account.body);
      check(line.top).isGreaterThan(before.top);
      check(_picker(tester).top).isCloseTo(line.bottom + _gap, 0.5);
    });

    testWidgets('scrolling the note moves the picker with the line', (
      tester,
    ) async {
      final account = _Account(body: _lines(30, 'milk ', at: 10));
      await _pump(tester, account);
      await _typeInTheBody(tester, account, _lines(30, 'milk #la', at: 10));
      final before = _picker(tester);

      final note = _noteScroll(tester);
      note.jumpTo(note.pixels + 80);
      await tester.pump();

      final caret = _typedAt(account.body, '#la').caret;
      final line = _caretLine(tester, _body, caret);
      check(_picker(tester).top).isCloseTo(before.top - 80, 0.5);
      check(_picker(tester).top).isCloseTo(line.bottom + _gap, 0.5);
    });

    testWidgets('with the keyboard up and the caret on the last visible '
        'line, the picker opens above it, every row in reach', (tester) async {
      final account = _Account(body: _lines(40, 'milk ', at: 39));
      await _pump(tester, account);
      await _raiseTheKeyboard(tester);

      await _typeAtTheEnd(tester, account, _lines(40, 'milk #la', at: 39));

      final line = _caretLine(tester, _body, account.body.length);
      check(_area(tester).contains(line.center)).isTrue();
      check(_picker(tester).bottom).isCloseTo(line.top - _gap, 0.5);
      await _checkEveryRowInReach(tester);
    });

    testWidgets('a row over the text below the line is picked, not the '
        'text under it', (tester) async {
      final account = _Account(body: _lines(30, 'milk ', at: 10));
      await _pump(tester, account);
      await _typeInTheBody(tester, account, _lines(30, 'milk #la', at: 10));

      await tester.tap(find.byKey(const Key('pick-l-2')));
      await tester.pumpAndSettle();

      final added = account.client.commands.whereType<Command_AddLabel>();
      check(added.single.labelId).equals('l-2');
      check(_bodyText(tester)).equals(_lines(30, 'milk ', at: 10));
    });

    testWidgets('at the largest font, with the keyboard up, every row is '
        'in reach inside the visible note area', (tester) async {
      final account = _Account(body: _lines(40, 'milk ', at: 39));
      await _pump(tester, account, textScale: 2);
      await _raiseTheKeyboard(tester);

      await _typeAtTheEnd(tester, account, _lines(40, 'milk #la', at: 39));

      await _checkEveryRowInReach(tester);
    });

    for (final (sideways, keyboard) in [(true, 200.0), (false, 560.0)]) {
      final held = sideways ? 'sideways' : 'upright';
      testWidgets('a # typed on a line scrolled out of view is placed where '
          'the field scrolls that line, every row in reach ($held, '
          '${keyboard.round()} dp keyboard)', (tester) async {
        final account = _Account(body: _lines(40, 'milk ', at: 39));
        await _pump(tester, account, sideways: sideways);
        await _raiseTheKeyboard(tester, height: keyboard);
        await tester.showKeyboard(_body);
        await tester.pumpAndSettle();
        _noteScroll(tester).jumpTo(0);
        await tester.pump();

        _typeOneFrame(tester, account, _lines(40, 'milk #l', at: 39));
        await tester.pumpAndSettle();

        final line = _caretLine(tester, _body, account.body.length);
        check(_area(tester).contains(line.center)).isTrue();
        await _checkEveryRowInReach(tester);
      });
    }
  });

  group('in a checklist', () {
    testWidgets('the picker opens under the line of the item being typed, '
        'low in a long list', (tester) async {
      final account = _Account(items: _items(20));
      await _pump(tester, account);

      await _typeInRow(tester, account, 'item 8', '#la');

      final field = _rowField('#la');
      final line = _caretLine(tester, field, '#la'.length);
      final hash = _caretLine(tester, field, 0);
      check(_picker(tester).top).isCloseTo(line.bottom + _gap, 0.5);
      check(_picker(tester).left).isCloseTo(hash.left, 0.5);
      final lastItem = tester.getRect(_rowField('item 19'));
      check(_picker(tester).bottom).isLessThan(lastItem.top);
    });

    testWidgets('a ticked item opens it the same way', (tester) async {
      final account = _Account(items: _items(9));
      account.ticked.addAll(['3', '4', '5', '6', '7', '8']);
      await _pump(tester, account);

      await _typeInRow(tester, account, 'item 3', 'item 3 #la');

      final field = _rowField('item 3 #la');
      final line = _caretLine(tester, field, 'item 3 #la'.length);
      check(_picker(tester).top).isCloseTo(line.bottom + _gap, 0.5);
      final lastTicked = tester.getRect(_rowField('item 8'));
      check(_picker(tester).top).isLessThan(lastTicked.top);
    });

    for (final keyboard in [300.0, 560.0]) {
      testWidgets('with a ${keyboard.round()} dp keyboard up, on the last '
          'visible item, every row is in reach inside the visible note '
          'area', (tester) async {
        final account = _Account(items: _items(20));
        await _pump(tester, account);
        await _raiseTheKeyboard(tester, height: keyboard);

        await _typeInRow(tester, account, 'item 19', 'item 19 #la');

        final field = _rowField('item 19 #la');
        final line = _caretLine(tester, field, 'item 19 #la'.length);
        check(_area(tester).contains(line.center)).isTrue();
        await _checkEveryRowInReach(tester);
      });
    }
  });
}

/// Between the line and the picker, `AtTheCaret.gap`.
const _gap = 4.0;

const _noteId = 'note-1';

/// Eight labels, each answering to `la`, so the picker is taller than
/// it may grow and its rows scroll.
final _labels = [
  for (var index = 1; index <= 8; index++)
    Label(id: 'l-$index', name: 'Label $index', trashed: false, aliases: []),
];

/// A docked keyboard on the test phone, in logical pixels.
const _keyboard = 300.0;

/// The test phone: 1080 by 2400 pixels at 2.625, upright or [sideways].
Future<void> _pump(
  WidgetTester tester,
  _Account account, {
  double textScale = 1,
  bool sideways = false,
}) async {
  tester.view.physicalSize = sideways
      ? const Size(2400, 1080)
      : const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  if (textScale != 1) {
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }
  await CoreHarness(
    core: account.client,
  ).pump(tester, (core) => NoteEditorScreen(core: core, noteId: _noteId));
}

Future<void> _raiseTheKeyboard(
  WidgetTester tester, {
  double height = _keyboard,
}) async {
  tester.view.viewInsets = FakeViewPadding(
    bottom: height * tester.view.devicePixelRatio,
  );
  await tester.pumpAndSettle();
}

/// [count] lines, the one [at] saying [saying], each other `line <n>`.
String _lines(int count, String saying, {required int at}) => [
  for (var index = 0; index < count; index++)
    index == at ? saying : 'line $index',
].join('\n');

/// Where [token] is in [text]: its `#`, and the caret at its end.
({int hash, int caret}) _typedAt(String text, String token) {
  final hash = text.indexOf(token);
  return (hash: hash, caret: hash + token.length);
}

final _body = find.byType(TextField).last;

String _bodyText(WidgetTester tester) =>
    tester.widget<TextField>(_body).controller!.text;

/// Types [text] into the body with the caret after its `#token`, and
/// has the core hold it as typed.
Future<void> _typeInTheBody(
  WidgetTester tester,
  _Account account,
  String text,
) async {
  await tester.showKeyboard(_body);
  _typeOneFrame(tester, account, text);
  await tester.pumpAndSettle();
}

/// The keyboard writing [text] with the caret after its `#token`; no
/// frame is drawn.
void _typeOneFrame(WidgetTester tester, _Account account, String text) {
  account.body = text;
  final hash = text.lastIndexOf('#');
  final end = text.indexOf(RegExp(r'\s'), hash);
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: end < 0 ? text.length : end),
    ),
  );
}

/// Types [text] into the body with the caret at its end, as the field
/// scrolls it into view.
Future<void> _typeAtTheEnd(
  WidgetTester tester,
  _Account account,
  String text,
) async {
  await tester.showKeyboard(_body);
  account.body = text;
  await tester.enterText(_body, text);
  await tester.pumpAndSettle();
}

/// The item field showing [text] now.
Finder _rowField(String text) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.controller?.text == text,
);

/// Types [text] into the item reading [was], caret at the end, and has
/// the core hold it as typed.
Future<void> _typeInRow(
  WidgetTester tester,
  _Account account,
  String was,
  String text,
) async {
  final field = _rowField(was);
  account.items = [
    for (final item in account.items!)
      item.text == was ? _item(item.id, text) : item,
  ];
  await tester.showKeyboard(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, text);
  await tester.pumpAndSettle();
}

/// The caret's line before [offset] in [field], on screen.
Rect _caretLine(WidgetTester tester, Finder field, int offset) {
  final editable = tester
      .state<EditableTextState>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      )
      .renderEditable;
  final local = editable.getLocalRectForCaret(TextPosition(offset: offset));
  return MatrixUtils.transformRect(editable.getTransformTo(null), local);
}

Rect _picker(WidgetTester tester) =>
    tester.getRect(find.byType(InlineLabelPicker));

/// The visible note area: under the app bar, over the bottom strip,
/// which stands on the keyboard.
Rect _area(WidgetTester tester) {
  final bar = tester.getRect(find.byType(AppBar));
  final strip = tester.getRect(find.byType(EditorBottomBar));
  return Rect.fromLTRB(0, bar.bottom, strip.right, strip.top);
}

ScrollPosition _noteScroll(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(SingleChildScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

/// The picker lies inside the visible note area, and each of its rows,
/// scrolled into view inside it, lies there too and takes a tap.
Future<void> _checkEveryRowInReach(WidgetTester tester) async {
  final area = _area(tester);
  check(_inside(area, _picker(tester)), because: '${_picker(tester)}').isTrue();
  final keys = [
    const Key('create-label'),
    for (final label in _labels) Key('pick-${label.id}'),
  ];
  final rows = find.descendant(
    of: find.byType(InlineLabelPicker),
    matching: find.byType(Scrollable),
  );
  for (final key in keys) {
    final row = find.byKey(key);
    await tester.scrollUntilVisible(row, 24, scrollable: rows);
    await tester.pumpAndSettle();
    final drawn = tester.getRect(row);
    check(_inside(area, drawn), because: '$key at $drawn').isTrue();
    final hit = tester.hitTestOnBinding(drawn.center);
    final target = tester.renderObject(row);
    check(
      hit.path.any((entry) => entry.target == target),
      because: '$key takes no tap',
    ).isTrue();
  }
}

bool _inside(Rect outer, Rect inner) =>
    inner.left >= outer.left - 0.5 &&
    inner.top >= outer.top - 0.5 &&
    inner.right <= outer.right + 0.5 &&
    inner.bottom <= outer.bottom + 0.5;

typedef _Item = ({String id, String text});

_Item _item(String id, String text) => (id: id, text: text);

List<_Item> _items(int count) => [
  for (var index = 0; index < count; index++) _item('$index', 'item $index'),
];

/// The account's labels and the one note, as the core answers them.
final class _Account {
  _Account({this.body = '', this.items}) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  /// What the note reads as while it is a text note.
  String body;

  /// The note's items while it is a checklist, in line order.
  List<_Item>? items;

  /// The ids of the ticked items.
  final ticked = <String>{};

  /// What a pass that pulled another device's edit raises.
  void editElsewhere(String text) {
    body = text;
    client.raise(
      const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
    );
  }

  Reply _answer(Command command) => switch (command) {
    Command_Note() => Reply.noteRead(note: _read()),
    Command_Edit(:final operation) => Reply.edited(
      changed: true,
      automatic: false,
      caret: answeredCaret(operation),
      canUndo: true,
      canRedo: false,
    ),
    Command_LabelsMatching(:final query) => Reply.labels(
      labels: [
        for (final label in _labels)
          if (label.name.toLowerCase().contains(query.toLowerCase())) label,
      ],
    ),
    _ => const Reply.done(),
  };

  Note _read() {
    final items = this.items;
    if (items == null) return noteSaying(body);
    return checklistOf(
      [
        for (final item in items)
          lineSaying(item.text, checked: ticked.contains(item.id)),
      ],
      unchecked: [
        for (final (line, item) in items.indexed)
          if (!ticked.contains(item.id)) rowOf(line, id: item.id),
      ],
      checked: [
        for (final (line, item) in items.indexed)
          if (ticked.contains(item.id)) rowOf(line, id: item.id),
      ],
    );
  }
}
