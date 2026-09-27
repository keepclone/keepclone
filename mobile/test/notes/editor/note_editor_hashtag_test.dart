import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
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

  /// What `CreateLabel` answers; a new label under `made` when unset.
  Reply? createAnswers;

  /// What `AddLabel` is refused with; taken when unset.
  Failure? addLabelRefused;

  int? _trashedAt;

  /// What a pass that pulled another device's trash raises.
  void trashElsewhere() {
    _trashedAt = 1;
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
    Command_Note() => Reply.noteRead(
      note: noteSaying(body, trashedAt: _trashedAt),
    ),
    Command_Edit() => const Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    ),
    Command_LabelsMatching(:final query) => _matched(query),
    Command_CreateLabel() =>
      createAnswers ?? const Reply.labelCreated(labelId: 'made'),
    Command_AddLabel() => _added(),
    _ => const Reply.done(),
  };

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
