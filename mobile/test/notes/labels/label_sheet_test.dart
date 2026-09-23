import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/labels/label_sheet_actions.dart';
import 'package:keepclone/notes/labels/widgets/label_sheet.dart';

import '../../support/fake_core_client.dart';

const _carried = [
  CarriedLabel(id: 'l-work', name: 'Work', coverage: LabelCoverage.all),
  CarriedLabel(id: 'l-home', name: 'Home', coverage: LabelCoverage.some),
  CarriedLabel(id: 'l-ideas', name: 'Ideas', coverage: LabelCoverage.none),
];

/// Opens the sheet over [noteIds] with [labels] as the read answered
/// them; every later read answers the same.
Future<FakeCoreClient> _open(
  WidgetTester tester, {
  List<CarriedLabel> labels = _carried,
  List<String> noteIds = const ['a', 'b'],
}) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_LabelsCarried() => Reply.labelsCarried(labels: labels),
      _ => const Reply.done(),
    },
  );
  final actions = LabelSheetActions(
    core: core,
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
