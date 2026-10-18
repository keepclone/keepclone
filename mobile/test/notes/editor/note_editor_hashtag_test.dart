import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/widgets/inline_label_picker.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import 'answered_caret.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

const _work = Label(id: 'l-work', name: 'Work', trashed: false, aliases: []);
const _strasse = Label(
  id: 'l-strasse',
  name: 'Straße',
  trashed: false,
  aliases: [],
);
const _zurich = Label(
  id: 'l-zurich',
  name: 'Zürich',
  trashed: false,
  aliases: [],
);
const _azure = Label(id: 'l-azure', name: 'Azure', trashed: false, aliases: []);
const _zug = Label(id: 'l-zug', name: 'Zug', trashed: false, aliases: []);
const _groceries = Label(
  id: 'l-groceries',
  name: 'Groceries',
  trashed: false,
  aliases: [],
);
const _wood = Label(id: 'l-wood', name: 'Wood', trashed: false, aliases: []);

/// The titles of the picker's rows, top to bottom.
List<String> _rows(WidgetTester tester) => [
  for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
    (tile.title! as Text).data!,
];

List<String> _asked(FakeCoreClient client, {int from = 0}) => [
  for (final command
      in client.commands.skip(from).whereType<Command_LabelsMatching>())
    command.query,
];

List<Operation> _edits(FakeCoreClient client, {int from = 0}) => [
  for (final command in client.commands.skip(from).whereType<Command_Edit>())
    command.operation,
];

void main() {
  testWidgets('a token is asked of the core, and its answer is drawn as '
      'given, in its order, under the create row', (tester) async {
    final account = _Account(
      onFile: [_azure, _zurich],
      matching: {
        'zur': [_azure, _zurich],
      },
    );
    await _pump(tester, account);

    await _typeInTheBody(tester, account, 'milk #zur');

    check(_asked(account.client)).deepEquals(['zur']);
    check(_rows(tester)).deepEquals(['Create "zur"', 'Azure', 'Zürich']);
  });

  testWidgets('a label the core answers is drawn whatever it carries: the '
      'core, not the picker, leaves the label trash out', (tester) async {
    const old = Label(id: 'l-old', name: 'Old', trashed: true, aliases: []);
    final account = _Account(
      onFile: const [],
      matching: {
        'old': [old],
      },
    );
    await _pump(tester, account);

    await _typeInTheBody(tester, account, 'milk #old');

    expect(find.byKey(const Key('pick-l-old')), findsOneWidget);
  });

  testWidgets('nothing is asked until a # is under the caret, and then '
      'the text after it, empty or not', (tester) async {
    final account = _Account(onFile: [_work]);
    await _pump(tester, account);

    await _typeInTheBody(tester, account, 'milk eggs');
    final before = _asked(account.client);
    await _typeInTheBody(tester, account, 'milk eggs #');

    check(before).isEmpty();
    check(_asked(account.client)).deepEquals(['']);
    check(_rows(tester)).deepEquals(['Work']);
  });

  testWidgets('an answer for a token typed past never replaces the rows '
      'of the token under the caret', (tester) async {
    final account = _Account(
      onFile: [_zug, _zurich],
      matching: {
        'zu': [_zug, _zurich],
        'zur': [_zurich],
      },
    );
    final core = WithholdingCore(
      account.client,
      withholds: (command) => command is Command_LabelsMatching,
    );
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #zu');
    await _typeInTheBody(tester, account, 'milk #zur');

    core.letThrough(_matching('zur'));
    await tester.pumpAndSettle();
    core.letThrough(_matching('zu'));
    await tester.pumpAndSettle();

    check(_rows(tester)).deepEquals(['Create "zur"', 'Zürich']);
  });

  testWidgets('the rows drawn stay while the next token\'s answer is out, '
      'and its answer replaces them', (tester) async {
    final account = _Account(
      onFile: [_zug, _zurich],
      matching: {
        'zu': [_zug, _zurich],
        'zur': [_zurich],
      },
    );
    final core = WithholdingCore(
      account.client,
      withholds: (command) => command is Command_LabelsMatching,
    );
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #zu');
    core.letThrough(_matching('zu'));
    await tester.pumpAndSettle();

    await _typeInTheBody(tester, account, 'milk #zur');
    final whileOut = _rows(tester);
    core.letThrough(_matching('zur'));
    await tester.pumpAndSettle();

    check(whileOut).deepEquals(['Create "zur"', 'Zug', 'Zürich']);
    check(_rows(tester)).deepEquals(['Create "zur"', 'Zürich']);
  });

  testWidgets('a create answered after more was typed asks again about '
      'the token under the caret now', (tester) async {
    final account = _Account(onFile: [_work]);
    final core = WithholdingCore(
      account.client,
      withholds: (command) => command is Command_CreateLabel,
    );
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #gy');
    await tester.tap(find.text('Create "gy"'));
    await tester.pump();
    await _typeInTheBody(tester, account, 'milk #gym');
    final from = account.client.commands.length;

    core.release();
    await tester.pumpAndSettle();

    check(_asked(account.client, from: from)).deepEquals(['gym']);
  });

  testWidgets('a refused search draws no label and still offers the '
      'create', (tester) async {
    final account = _Account(onFile: [_work])
      ..matchingRefused = const Failure.signedOut();
    await _pump(tester, account);

    await _typeInTheBody(tester, account, 'milk #wo');

    check(_rows(tester)).deepEquals(['Create "wo"']);
  });

  testWidgets('a name a label has in another case is still offered to '
      'create, first', (tester) async {
    final account = _Account(onFile: [_work]);
    await _pump(tester, account);

    await _typeInTheBody(tester, account, 'milk #work');

    expect(find.text('Create "work"'), findsOneWidget);
    final rows = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    check(rows.first.key).equals(const Key('create-label'));
    check(rows.length).equals(2);
  });

  testWidgets('a create the core refuses as in use ends on the label '
      'that holds the name', (tester) async {
    final account = _Account(onFile: [_work, _strasse])
      ..createAnswers = const Reply.refused(
        failure: Failure.labelNameInUse(name: 'strasse', labelId: 'l-strasse'),
      );
    await _pump(tester, account);
    await _typeInTheBody(tester, account, 'milk #strasse');

    await tester.tap(find.text('Create "strasse"'));
    await tester.pumpAndSettle();

    final created = account.client.commands.whereType<Command_CreateLabel>();
    check(created.single.name).equals('strasse');
    final added = account.client.commands.whereType<Command_AddLabel>();
    check(added.single.labelId).equals('l-strasse');
    check(_bodyField(tester).controller!.text).equals('milk ');
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a create refused otherwise is said, and the token stays', (
    tester,
  ) async {
    final account = _Account(onFile: [_strasse])
      ..createAnswers = const Reply.refused(failure: Failure.signedOut());
    await _pump(tester, account);
    await _typeInTheBody(tester, account, 'milk #strasse');

    await tester.tap(find.text('Create "strasse"'));
    await tester.pumpAndSettle();

    expect(
      find.text('This device is no longer signed in to the account.'),
      findsOneWidget,
    );
    check(_bodyField(tester).controller!.text).equals('milk #strasse');
    check(account.client.commands.whereType<Command_AddLabel>()).isEmpty();
  });

  testWidgets('a create the core does not answer is said, never dropped', (
    tester,
  ) async {
    final account = _Account(onFile: [_work])
      ..createAnswers = const Reply.done();
    await _pump(tester, account);
    await _typeInTheBody(tester, account, 'milk #gym');

    await tester.tap(find.text('Create "gym"'));
    await tester.pumpAndSettle();

    expect(
      find.text('The app could not reach its own core. Try again.'),
      findsOneWidget,
    );
    check(_bodyField(tester).controller!.text).equals('milk #gym');
  });

  testWidgets('a pick refused because the label is gone says so, and the '
      'token stays', (tester) async {
    final account = _Account(onFile: [_work])
      ..addLabelRefused = const Failure.noSuchLabel(labelId: 'l-work');
    await _pump(tester, account);
    await _typeInTheBody(tester, account, 'milk #wo');

    await tester.tap(find.byKey(const Key('pick-l-work')));
    await tester.pumpAndSettle();

    expect(find.text('That label is no longer there.'), findsOneWidget);
    check(_bodyField(tester).controller!.text).equals('milk #wo');
  });

  testWidgets('a picked label goes on the note and the token comes off', (
    tester,
  ) async {
    final account = _Account(onFile: [_work]);
    await _pump(tester, account);
    await _typeInTheBody(tester, account, 'milk #wo');

    await tester.tap(find.byKey(const Key('pick-l-work')));
    await tester.pumpAndSettle();

    final added = account.client.commands.whereType<Command_AddLabel>();
    check(added.single.labelId).equals('l-work');
    check(_bodyField(tester).controller!.text).equals('milk ');
  });

  testWidgets('no sentence renders what a refusal carries', (tester) async {
    final account = _Account(onFile: [_work])
      ..createAnswers = const Reply.refused(
        failure: Failure.internal(message: 'core-words'),
      );
    await _pump(tester, account);
    await _typeInTheBody(tester, account, 'milk #gym');

    await tester.tap(find.text('Create "gym"'));
    await tester.pumpAndSettle();

    expect(
      find.text('Your labels could not be changed. Try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('core-words'), findsNothing);
  });

  testWidgets('a create answered after another device trashed the note '
      'puts no label on it, and the token stays', (tester) async {
    final account = _Account(onFile: [_work]);
    final core = WithholdingCore(
      account.client,
      withholds: (command) => command is Command_CreateLabel,
    );
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #gym');
    await tester.tap(find.text('Create "gym"'));
    await tester.pump();

    account.trashElsewhere();
    await tester.pumpAndSettle();
    core.release();
    await tester.pumpAndSettle();

    // In send order the create answers before the read the trash asked
    // for, so the editor may still send its AddLabel; the core refuses
    // it for the trashed note.
    check(account.labelsPut).equals(0);
    check(_bodyField(tester).controller!.text).equals('milk #gym');
    check(_bodyField(tester).readOnly).isTrue();
    expect(find.text('This note was moved to Trash.'), findsOneWidget);
  });

  testWidgets('a token another device moved while a create was out is '
      'left where it now stands, and nothing else is taken off', (
    tester,
  ) async {
    final account = _Account(onFile: [_work]);
    final core = WithholdingCore(
      account.client,
      withholds: (command) => command is Command_CreateLabel,
    );
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #gym');
    await tester.tap(find.text('Create "gym"'));
    await tester.pump();

    account.editElsewhere('eggs milk #gym');
    await tester.pumpAndSettle();
    core.release();
    await tester.pumpAndSettle();

    final added = account.client.commands.whereType<Command_AddLabel>();
    check(added.single.labelId).equals('made');
    check(_bodyField(tester).controller!.text).equals('eggs milk #gym');
  });

  group('in a checklist row', () {
    testWidgets('a token typed in an item is asked of the core, and its '
        'answer is drawn under the create row', (tester) async {
      final account = _Account(onFile: [_groceries, _work])
        ..items = [_item('a', 'milk'), _item('b', 'eggs')];
      await _pump(tester, account);

      await _typeInRow(tester, account, 'b', 'eggs #gro');

      check(_asked(account.client)).deepEquals(['gro']);
      check(_rows(tester)).deepEquals(['Create "gro"', 'Groceries']);
    });

    testWidgets('a token typed in a ticked item is offered as in an '
        'unticked one', (tester) async {
      final account = _Account(onFile: [_groceries])
        ..items = [_item('a', 'milk'), _item('b', 'eggs', ticked: true)];
      await _pump(tester, account);

      await _typeInRow(tester, account, 'b', 'eggs #gro');

      check(_asked(account.client)).deepEquals(['gro']);
      check(_rows(tester)).deepEquals(['Create "gro"', 'Groceries']);
    });

    testWidgets('a pick puts the label on the note and takes the token off '
        'that item, as an edit, and off no other', (tester) async {
      final account = _Account(onFile: [_groceries])
        ..items = [_item('a', 'eggs #gro'), _item('b', 'milk')];
      await _pump(tester, account);
      await _typeInRow(tester, account, 'b', 'milk #gro');
      final from = account.client.commands.length;

      await tester.tap(find.byKey(const Key('pick-l-groceries')));
      await tester.pumpAndSettle();

      final added = account.client.commands.whereType<Command_AddLabel>();
      check(added.single.labelId).equals('l-groceries');
      check(
        _edits(account.client, from: from),
      ).deepEquals([const Operation.deleteText(at: 15, end: 19)]);
      check(_rowTexts(tester)).deepEquals(['eggs #gro', 'milk ']);
    });

    testWidgets('a create in use ends on the label holding the name, and '
        'the token comes off the item', (tester) async {
      final account = _Account(onFile: [_groceries])
        ..items = [_item('a', 'milk')]
        ..createAnswers = const Reply.refused(
          failure: Failure.labelNameInUse(
            name: 'groceries',
            labelId: 'l-groceries',
          ),
        );
      await _pump(tester, account);
      await _typeInRow(tester, account, 'a', 'milk #groceries');

      await tester.tap(find.text('Create "groceries"'));
      await tester.pumpAndSettle();

      final added = account.client.commands.whereType<Command_AddLabel>();
      check(added.single.labelId).equals('l-groceries');
      check(_rowTexts(tester)).deepEquals(['milk ']);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a create refused otherwise is said, and the item keeps '
        'its token, with no edit sent', (tester) async {
      final account = _Account(onFile: [_groceries])
        ..items = [_item('a', 'milk')]
        ..createAnswers = const Reply.refused(failure: Failure.signedOut());
      await _pump(tester, account);
      await _typeInRow(tester, account, 'a', 'milk #gym');
      final from = account.client.commands.length;

      await tester.tap(find.text('Create "gym"'));
      await tester.pumpAndSettle();

      expect(
        find.text('This device is no longer signed in to the account.'),
        findsOneWidget,
      );
      check(_rowTexts(tester)).deepEquals(['milk #gym']);
      check(account.client.commands.whereType<Command_AddLabel>()).isEmpty();
      check(_edits(account.client, from: from)).isEmpty();
    });

    testWidgets('the focus moving on to an item with no token under its '
        'caret closes the picker', (tester) async {
      final account = _Account(onFile: [_groceries, _work])
        ..items = [
          _item('a', 'milk'),
          _item('b', 'bread #wo'),
          _item('c', 'eggs'),
        ];
      await _pump(tester, account);
      await _typeInRow(tester, account, 'a', 'milk #gro');
      await tester.showKeyboard(_rowField('bread #wo'));
      await tester.pumpAndSettle();
      final drawnBefore = find.byType(InlineLabelPicker).evaluate().length;

      await tester.showKeyboard(_rowField('eggs'));
      await tester.pumpAndSettle();

      check(drawnBefore).equals(1);
      expect(find.byType(InlineLabelPicker), findsNothing);
    });

    testWidgets('the focus moving on to an item with a token under its '
        'caret asks about that token and draws its answer', (tester) async {
      final account = _Account(onFile: [_groceries, _work])
        ..items = [
          _item('a', 'milk'),
          _item('b', 'bread'),
          _item('c', 'eggs #wo'),
        ];
      await _pump(tester, account);
      await _typeInRow(tester, account, 'a', 'milk #gro');
      await tester.showKeyboard(_rowField('bread'));
      await tester.pumpAndSettle();

      await tester.showKeyboard(_rowField('eggs #wo'));
      await tester.pumpAndSettle();

      check(_asked(account.client)).deepEquals(['gro', 'wo']);
      check(_rows(tester)).deepEquals(['Create "wo"', 'Work']);
    });

    testWidgets('an item another device deleted while a create was out '
        'gets the label on the note, and no other item changes', (
      tester,
    ) async {
      final account = _Account(onFile: [_work])
        ..items = [_item('a', 'eggs'), _item('b', 'milk #gym')];
      final core = WithholdingCore(
        account.client,
        withholds: (command) => command is Command_CreateLabel,
      );
      await _pumpOver(tester, account, core);
      await _typeInRow(tester, account, 'a', 'eggs #gym');
      await tester.tap(find.text('Create "gym"'));
      await tester.pump();

      account.itemsElsewhere([_item('b', 'milk #gym')]);
      await tester.pumpAndSettle();
      core.release();
      await tester.pumpAndSettle();

      final added = account.client.commands.whereType<Command_AddLabel>();
      check(added.single.labelId).equals('made');
      check(_rowTexts(tester)).deepEquals(['milk #gym']);
    });
  });

  group('when the labels change while the picker is open', () {
    testWidgets('a label renamed elsewhere shows its new name with no '
        'keystroke', (tester) async {
      final account = _Account(onFile: [_work]);
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'milk #wo');

      account.labelsChangedElsewhere([_renamed('Workout')]);
      await tester.pumpAndSettle();

      check(_rows(tester)).deepEquals(['Create "wo"', 'Workout']);
    });

    testWidgets('a label renamed to a name the token no longer matches '
        'leaves the rows', (tester) async {
      final account = _Account(onFile: [_work, _groceries]);
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'milk #o');

      account.labelsChangedElsewhere([_renamed('Gym'), _groceries]);
      await tester.pumpAndSettle();

      check(_rows(tester)).deepEquals(['Create "o"', 'Groceries']);
    });

    testWidgets('a label trashed elsewhere leaves the rows', (tester) async {
      final account = _Account(onFile: [_work]);
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'milk #wo');

      account.labelsChangedElsewhere([_trashed(_work)]);
      await tester.pumpAndSettle();

      check(_rows(tester)).deepEquals(['Create "wo"']);
    });

    testWidgets('a label made elsewhere that matches the token joins the '
        'rows', (tester) async {
      final account = _Account(onFile: [_work]);
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'milk #wo');

      account.labelsChangedElsewhere([_wood, _work]);
      await tester.pumpAndSettle();

      check(_rows(tester)).deepEquals(['Create "wo"', 'Wood', 'Work']);
    });

    testWidgets('a label renamed elsewhere shows its new name under a '
        'token in a checklist item', (tester) async {
      final account = _Account(onFile: [_work])
        ..items = [_item('a', 'milk'), _item('b', 'eggs')];
      await _pump(tester, account);
      await _typeInRow(tester, account, 'b', 'eggs #wo');

      account.labelsChangedElsewhere([_renamed('Workout')]);
      await tester.pumpAndSettle();

      check(_rows(tester)).deepEquals(['Create "wo"', 'Workout']);
    });

    testWidgets('an answer to an ask made before the labels changed is '
        'never drawn once they have', (tester) async {
      final account = _Account(onFile: [_work]);
      final core = WithholdingCore(
        account.client,
        withholds: (command) => command is Command_LabelsMatching,
      );
      await _pumpOver(tester, account, core);
      await _typeInTheBody(tester, account, 'milk #wo');
      account.labelsChangedElsewhere([_renamed('Workout')]);
      await tester.pumpAndSettle();

      core.releaseOldest();
      await tester.pumpAndSettle();
      final beforeTheLast = _rows(tester);
      core.release();
      await tester.pumpAndSettle();

      check(core.holding).equals(0);
      check(beforeTheLast).deepEquals(['Create "wo"']);
      check(_rows(tester)).deepEquals(['Create "wo"', 'Workout']);
    });

    testWidgets('with no token under the caret the core is asked '
        'nothing', (tester) async {
      final account = _Account(onFile: [_work]);
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'milk #wo');
      await _typeInTheBody(tester, account, 'milk eggs');
      final from = account.client.commands.length;

      account.labelsChangedElsewhere([_renamed('Workout')]);
      await tester.pumpAndSettle();

      check(_asked(account.client, from: from)).isEmpty();
    });

    testWidgets('a token asked before the labels changed is asked afresh '
        'when it is under the caret again', (tester) async {
      final account = _Account(onFile: [_work]);
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'milk #wo');
      await _typeInTheBody(tester, account, 'milk ');
      account.labelsChangedElsewhere([_renamed('Workout')]);
      await tester.pumpAndSettle();
      final from = account.client.commands.length;

      await _typeInTheBody(tester, account, 'milk #wo');

      check(_asked(account.client, from: from)).deepEquals(['wo']);
      check(_rows(tester)).deepEquals(['Create "wo"', 'Workout']);
    });

    testWidgets('a change after the editor has closed asks nothing and '
        'throws nothing: nothing of the editor listens any more', (
      tester,
    ) async {
      final account = _Account(onFile: [_work]);
      await _pump(tester, account);
      await _typeInTheBody(tester, account, 'milk #wo');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      final from = account.client.commands.length;

      account.labelsChangedElsewhere([_renamed('Workout')]);
      await tester.pumpAndSettle();

      check(_asked(account.client, from: from)).isEmpty();
      check(tester.takeException()).isNull();
      check(account.client.hasListeners).isFalse();
    });
  });
}

/// [_work] as it reads once renamed to [name] elsewhere: the same id.
Label _renamed(String name) =>
    Label(id: _work.id, name: name, trashed: false, aliases: const []);

Label _trashed(Label label) =>
    Label(id: label.id, name: label.name, trashed: true, aliases: const []);

Future<void> _pump(WidgetTester tester, _Account account) => CoreHarness(
  core: account.client,
).pump(tester, (core) => NoteEditorScreen(core: core, noteId: _noteId));

/// The editor over `core`, a client standing in front of the account's.
Future<void> _pumpOver(
  WidgetTester tester,
  _Account account,
  CoreClient core,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: NoteEditorScreen(core: core, noteId: _noteId),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(account.client.close);
}

/// Types `text` into the body, and has the core hold it as typed.
Future<void> _typeInTheBody(
  WidgetTester tester,
  _Account account,
  String text,
) async {
  await tester.tap(find.byType(TextField).last);
  await tester.pump();
  account.body = text;
  await tester.enterText(find.byType(TextField).last, text);
  await tester.pumpAndSettle();
}

TextField _bodyField(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).last;

/// One checklist item: the row's id, its text, and whether it is ticked.
typedef _Item = ({String id, String text, bool ticked});

_Item _item(String id, String text, {bool ticked = false}) =>
    (id: id, text: text, ticked: ticked);

/// The item field showing `text` now.
Finder _rowField(String text) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.controller?.text == text,
);

/// Types `text` into the item `id`, and has the core hold it as typed.
Future<void> _typeInRow(
  WidgetTester tester,
  _Account account,
  String id,
  String text,
) async {
  final items = account.items!;
  final field = _rowField(items.firstWhere((item) => item.id == id).text);
  account.items = [
    for (final item in items)
      item.id == id ? _item(id, text, ticked: item.ticked) : item,
  ];
  await tester.tap(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.pumpAndSettle();
}

/// The items' texts as drawn, unticked first; the title's field, drawn
/// above them, is left out.
List<String> _rowTexts(WidgetTester tester) => [
  for (final field in tester.widgetList<TextField>(find.byType(TextField)))
    field.controller!.text,
].skip(1).toList();

/// The account's labels and the one note, as the core answers them.
final class _Account {
  _Account({required this.onFile, this.matching = const {}}) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  /// The account's labels, as `LabelsMatching` filters them; a test
  /// changes them through [labelsChangedElsewhere].
  List<Label> onFile;

  /// What `LabelsMatching` answers for a query, where a test says: the
  /// core's fold, written out for the accented names it is about. Any
  /// other query is answered with the active labels on file whose name
  /// contains it, case ignored — what that fold amounts to on names
  /// with no accent in them.
  final Map<String, List<Label>> matching;

  /// What `LabelsMatching` is refused with; answered when unset.
  Failure? matchingRefused;

  /// What the note reads as; the test sets it to what it types.
  String body = 'milk ';

  /// The note's items while it is a checklist, in line order; null
  /// while it is a text note reading as [body].
  List<_Item>? items;

  /// What `CreateLabel` answers; a new label under `made` when unset.
  Reply? createAnswers;

  /// What `AddLabel` is refused with; taken when unset.
  Failure? addLabelRefused;

  /// Where an edit says the caret went: the real core's answer
  /// ([answeredCaret]) unless a test says otherwise for the operations
  /// it is about.
  int? Function(Operation operation) caretFor = answeredCaret;

  int? _trashedAt;

  /// What a pass that pulled another device's trash raises.
  void trashElsewhere() {
    _trashedAt = 1;
    client.raise(_remoteChange);
  }

  /// What a pass that pulled another device's edit of the items raises.
  void itemsElsewhere(List<_Item> next) {
    items = next;
    client.raise(_remoteChange);
  }

  /// What a pass that pulled another device's edit raises.
  void editElsewhere(String text) {
    body = text;
    client.raise(_remoteChange);
  }

  /// What a pass that pulled another device's labels raises, or the
  /// labels screen writing them: no payload, only that they moved.
  void labelsChangedElsewhere(List<Label> next) {
    onFile = next;
    client.raise(const CoreEvent.labelsChanged());
  }

  static const _remoteChange = CoreEvent.noteChanged(
    noteId: _noteId,
    origin: Origin.remote(),
  );

  Reply _answer(Command command) => switch (command) {
    Command_Note() => Reply.noteRead(note: _read()),
    Command_Edit(:final operation) => Reply.edited(
      changed: true,
      automatic: false,
      caret: caretFor(operation),
      canUndo: true,
      canRedo: false,
    ),
    Command_LabelsMatching(:final query) => _matched(query),
    Command_CreateLabel() =>
      createAnswers ?? const Reply.labelCreated(labelId: 'made'),
    Command_AddLabel() => _added(),
    _ => const Reply.done(),
  };

  Note _read() {
    final items = this.items;
    if (items == null) return noteSaying(body, trashedAt: _trashedAt);
    return checklistOf(
      [for (final item in items) lineSaying(item.text, checked: item.ticked)],
      unchecked: [
        for (final (line, item) in items.indexed)
          if (!item.ticked) rowOf(line, id: item.id),
      ],
      checked: [
        for (final (line, item) in items.indexed)
          if (item.ticked) rowOf(line, id: item.id),
      ],
      trashedAt: _trashedAt,
    );
  }

  Reply _matched(String query) {
    if (matchingRefused case final refusal?) {
      return Reply.refused(failure: refusal);
    }
    final typed = query.toLowerCase();
    final labels =
        matching[query] ??
        [
          for (final label in onFile)
            if (!label.trashed && label.name.toLowerCase().contains(typed))
              label,
        ];
    return Reply.labels(labels: labels);
  }

  /// How many `AddLabel`s were taken.
  var labelsPut = 0;

  /// Refused `NoteInTrash` for a note in the trash, as the core refuses
  /// every write into one (`application.rs` `writes_into_the_note`).
  Reply _added() {
    if (_trashedAt != null) {
      return const Reply.refused(failure: Failure.noteInTrash(noteId: _noteId));
    }
    final refused = addLabelRefused;
    if (refused != null) {
      return Reply.refused(failure: refused);
    }
    labelsPut += 1;
    return const Reply.done();
  }
}

/// Picks the `LabelsMatching` asked about [query].
bool Function(Command command) _matching(String query) =>
    (command) => command is Command_LabelsMatching && command.query == query;
