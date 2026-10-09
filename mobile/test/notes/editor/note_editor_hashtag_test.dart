import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/widgets/inline_label_picker.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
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
    final core = _MatchingHeld(account.client);
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #zu');
    await _typeInTheBody(tester, account, 'milk #zur');

    core.answer('zur');
    await tester.pumpAndSettle();
    core.answer('zu');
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
    final core = _MatchingHeld(account.client);
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #zu');
    core.answer('zu');
    await tester.pumpAndSettle();

    await _typeInTheBody(tester, account, 'milk #zur');
    final whileOut = _rows(tester);
    core.answer('zur');
    await tester.pumpAndSettle();

    check(whileOut).deepEquals(['Create "zur"', 'Zug', 'Zürich']);
    check(_rows(tester)).deepEquals(['Create "zur"', 'Zürich']);
  });

  testWidgets('a create answered after more was typed asks again about '
      'the token under the caret now', (tester) async {
    final account = _Account(onFile: [_work]);
    final core = _CreateHeld(account.client);
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #gy');
    await tester.tap(find.text('Create "gy"'));
    await tester.pump();
    await _typeInTheBody(tester, account, 'milk #gym');
    final from = account.client.commands.length;

    core.answerTheCreate();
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
    final core = _CreateHeld(account.client);
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #gym');
    await tester.tap(find.text('Create "gym"'));
    await tester.pump();

    account.trashElsewhere();
    await tester.pumpAndSettle();
    core.answerTheCreate();
    await tester.pumpAndSettle();

    check(account.client.commands.whereType<Command_AddLabel>()).isEmpty();
    check(_bodyField(tester).controller!.text).equals('milk #gym');
    check(_bodyField(tester).readOnly).isTrue();
    expect(find.text('This note was moved to Trash.'), findsOneWidget);
  });

  testWidgets('a token another device moved while a create was out is '
      'left where it now stands, and nothing else is taken off', (
    tester,
  ) async {
    final account = _Account(onFile: [_work]);
    final core = _CreateHeld(account.client);
    await _pumpOver(tester, account, core);
    await _typeInTheBody(tester, account, 'milk #gym');
    await tester.tap(find.text('Create "gym"'));
    await tester.pump();

    account.editElsewhere('eggs milk #gym');
    await tester.pumpAndSettle();
    core.answerTheCreate();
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
      final core = _CreateHeld(account.client);
      await _pumpOver(tester, account, core);
      await _typeInRow(tester, account, 'a', 'eggs #gym');
      await tester.tap(find.text('Create "gym"'));
      await tester.pump();

      account.itemsElsewhere([_item('b', 'milk #gym')]);
      await tester.pumpAndSettle();
      core.answerTheCreate();
      await tester.pumpAndSettle();

      final added = account.client.commands.whereType<Command_AddLabel>();
      check(added.single.labelId).equals('made');
      check(_rowTexts(tester)).deepEquals(['milk #gym']);
    });
  });
}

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
  final List<Label> onFile;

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

  Reply _added() {
    final refused = addLabelRefused;
    return refused == null
        ? const Reply.done()
        : Reply.refused(failure: refused);
  }
}

/// The account's client with `CreateLabel`'s answer held until the test
/// lets it go: a create still out when a pass lands.
final class _CreateHeld implements CoreClient {
  _CreateHeld(this._client);

  final FakeCoreClient _client;
  final _held = Completer<void>();

  void answerTheCreate() => _held.complete();

  @override
  Stream<CoreEvent> get events => _client.events;

  @override
  Sent send(Command command) {
    final sent = _client.send(command);
    if (command is! Command_CreateLabel) return sent;
    return Sent(sent.commandId, _held.future.then((_) => sent.reply));
  }
}

/// The account's client with each `LabelsMatching` answer held until the
/// test lets that query's go, in whatever order it chooses.
final class _MatchingHeld implements CoreClient {
  _MatchingHeld(this._client);

  final FakeCoreClient _client;
  final _held = <String, Completer<void>>{};

  void answer(String query) => _held[query]!.complete();

  @override
  Stream<CoreEvent> get events => _client.events;

  @override
  Sent send(Command command) {
    final sent = _client.send(command);
    if (command is! Command_LabelsMatching) return sent;
    final held = _held.putIfAbsent(command.query, Completer<void>.new);
    return Sent(sent.commandId, held.future.then((_) => sent.reply));
  }
}
