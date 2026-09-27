import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/labels/label_sheet_actions.dart';
import 'package:keepclone/notes/labels/widgets/label_sheet.dart';

import '../../support/fake_core_client.dart';

const _carried = [
  CarriedLabel(id: 'l-work', name: 'Work', coverage: LabelCoverage.all),
  CarriedLabel(id: 'l-home', name: 'Home', coverage: LabelCoverage.some),
  CarriedLabel(id: 'l-ideas', name: 'Ideas', coverage: LabelCoverage.none),
];

const _accented = [
  CarriedLabel(id: 'l-work', name: 'Work', coverage: LabelCoverage.none),
  CarriedLabel(id: 'l-zurich', name: 'Zürich', coverage: LabelCoverage.some),
  CarriedLabel(
    id: 'l-zurichberg',
    name: 'Zürichberg',
    coverage: LabelCoverage.all,
  ),
  CarriedLabel(id: 'l-zug', name: 'Zug', coverage: LabelCoverage.none),
];

/// Opens the sheet over [noteIds] with [labels] as the read answered
/// them; every later read answers the same. `LabelsMatching` answers
/// the ids [matching] gives a query, none for a query it lacks, and is
/// refused for a query in [refusing]. The sheet sends through [over]
/// when given, a client standing in front of the fake.
Future<FakeCoreClient> _open(
  WidgetTester tester, {
  List<CarriedLabel> labels = _carried,
  List<String> noteIds = const ['a', 'b'],
  Map<String, List<String>> matching = const {},
  Set<String> refusing = const {},
  CoreClient Function(FakeCoreClient core)? over,
}) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_LabelsCarried() => Reply.labelsCarried(labels: labels),
      Command_LabelsMatching(:final query) when refusing.contains(query) =>
        const Reply.refused(failure: Failure.internal(message: 'no')),
      Command_LabelsMatching(:final query) => _matched(
        matching[query] ?? const [],
        labels,
      ),
      _ => const Reply.done(),
    },
  );
  final actions = LabelSheetActions(
    core: over?.call(core) ?? core,
    noteIds: noteIds,
    run: (noteIds, act) async {
      for (final noteId in noteIds) {
        await act(noteId);
      }
      return const {};
    },
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showLabelSheet(context, actions: actions, labels: labels),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  addTearDown(core.close);
  return core;
}

/// The fake with each `LabelsMatching` answer held until the test lets
/// that query's go, in whatever order it chooses.
final class _MatchingHeld implements CoreClient {
  _MatchingHeld(this._core);

  final FakeCoreClient _core;
  final _held = <String, Completer<void>>{};

  void answer(String query) => _held[query]!.complete();

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    if (command is! Command_LabelsMatching) return sent;
    final held = _held.putIfAbsent(command.query, Completer<void>.new);
    return Sent(sent.commandId, held.future.then((_) => sent.reply));
  }
}

/// The core's answer to a search: the active labels named by [ids], in
/// the order the list answers them.
Reply _matched(List<String> ids, List<CarriedLabel> labels) {
  return Reply.labels(
    labels: [
      for (final label in labels)
        if (ids.contains(label.id))
          Label(id: label.id, name: label.name, trashed: false, aliases: []),
    ],
  );
}

/// The names of the label rows drawn, top to bottom.
List<String> _drawn(WidgetTester tester) => [
  for (final tile in tester.widgetList<CheckboxListTile>(
    find.byType(CheckboxListTile),
  ))
    (tile.title! as Text).data!,
];

List<String> _searched(FakeCoreClient core) => [
  for (final command in core.commands.whereType<Command_LabelsMatching>())
    command.query,
];

bool? _valueOf(WidgetTester tester, String name) => tester
    .widget<CheckboxListTile>(
      find.ancestor(
        of: find.text(name),
        matching: find.byType(CheckboxListTile),
      ),
    )
    .value;

void main() {
  testWidgets('the labels come in the order the read answered them', (
    tester,
  ) async {
    await _open(tester);

    final work = tester.getTopLeft(find.text('Work')).dy;
    final home = tester.getTopLeft(find.text('Home')).dy;
    final ideas = tester.getTopLeft(find.text('Ideas')).dy;
    check(work).isLessThan(home);
    check(home).isLessThan(ideas);
  });

  testWidgets('ticked for all, dashed for some, empty for none', (
    tester,
  ) async {
    await _open(tester);

    check(_valueOf(tester, 'Work')).equals(true);
    check(_valueOf(tester, 'Home')).isNull();
    check(_valueOf(tester, 'Ideas')).equals(false);
  });

  testWidgets('the title counts the notes it acts on', (tester) async {
    await _open(tester);
    expect(find.text('Label 2 notes'), findsOneWidget);
  });

  testWidgets('one note is a note', (tester) async {
    await _open(tester, noteIds: const ['a']);
    expect(find.text('Label note'), findsOneWidget);
  });

  testWidgets('no labels and nothing typed says so', (tester) async {
    await _open(tester, labels: const []);
    expect(find.text('No labels yet'), findsOneWidget);
  });

  testWidgets('the field offers a create even where nothing matches', (
    tester,
  ) async {
    await _open(tester, labels: const []);

    await tester.enterText(find.byType(TextField), 'Errands');
    await tester.pumpAndSettle();

    expect(find.text('Create "Errands"'), findsOneWidget);
    expect(find.text('No labels yet'), findsNothing);
  });

  testWidgets('typing draws the rows the core matched, with their marks, '
      'in the order the read answered them', (tester) async {
    await _open(
      tester,
      labels: _accented,
      matching: {
        'zurich': ['l-zurich', 'l-zurichberg'],
      },
    );

    await tester.enterText(find.byType(TextField), 'zurich');
    await tester.pumpAndSettle();

    check(_drawn(tester)).deepEquals(['Zürich', 'Zürichberg']);
    check(_valueOf(tester, 'Zürich')).isNull();
    check(_valueOf(tester, 'Zürichberg')).equals(true);
  });

  testWidgets('an emptied field draws every row and asks nothing', (
    tester,
  ) async {
    final core = await _open(
      tester,
      labels: _accented,
      matching: {
        'zug': ['l-zug'],
      },
    );
    await tester.enterText(find.byType(TextField), 'zug');
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();

    check(_searched(core)).deepEquals(['zug']);
    check(_drawn(tester)).deepEquals(['Work', 'Zürich', 'Zürichberg', 'Zug']);
  });

  testWidgets('a match that fails keeps the rows drawn and says so', (
    tester,
  ) async {
    await _open(
      tester,
      labels: _accented,
      matching: {
        'zurich': ['l-zurich', 'l-zurichberg'],
      },
      refusing: {'zurichb'},
    );
    await tester.enterText(find.byType(TextField), 'zurich');
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'zurichb');
    await tester.pumpAndSettle();

    check(_drawn(tester)).deepEquals(['Zürich', 'Zürichberg']);
    expect(find.text('The labels could not be read. Try again.'), findsOne);
  });

  testWidgets('a match for text the field no longer holds is not drawn', (
    tester,
  ) async {
    late _MatchingHeld held;
    await _open(
      tester,
      labels: _accented,
      matching: {
        'zu': ['l-zurich', 'l-zurichberg', 'l-zug'],
        'zur': ['l-zurich', 'l-zurichberg'],
      },
      over: (core) => held = _MatchingHeld(core),
    );
    await tester.enterText(find.byType(TextField), 'zu');
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'zur');
    await tester.pump();

    held.answer('zur');
    await tester.pumpAndSettle();
    held.answer('zu');
    await tester.pumpAndSettle();

    check(_drawn(tester)).deepEquals(['Zürich', 'Zürichberg']);
  });

  testWidgets('a match that answers after one failed takes the sentence '
      'away', (tester) async {
    await _open(
      tester,
      labels: _accented,
      matching: {
        'zug': ['l-zug'],
      },
      refusing: {'zu'},
    );
    await tester.enterText(find.byType(TextField), 'zu');
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'zug');
    await tester.pumpAndSettle();

    check(_drawn(tester)).deepEquals(['Zug']);
    expect(find.text('The labels could not be read. Try again.'), findsNothing);
  });

  testWidgets('a tapped row keeps its mark until the core answers', (
    tester,
  ) async {
    // Every read answers the same marks, so a tick that moved on the
    // tap alone would show here.
    final core = await _open(tester);

    await tester.tap(find.text('Ideas'));
    await tester.pumpAndSettle();

    check(core.commands.whereType<Command_AddLabel>()).length.equals(2);
    check(_valueOf(tester, 'Ideas')).equals(false);
  });
}
