import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/golden_path.dart';

/// The editor drawing a checklist the real core answered, rather than
/// one a test wrote: the `checklist` walk under
/// `core/crates/keepclone-core/fixtures/golden-path/`, which the core's
/// own test replays through a real `Session`.
///
/// The rows' parents, the context row and the ids they share are the
/// part a hand-written checklist is most likely to get wrong, and here
/// none of them is written by hand.
void main() {
  testWidgets('the editor draws a recorded checklist: the nested row under '
      'its parent, the greyed parent above the ticked row', (tester) async {
    await _pump(tester);

    check(_top(tester, 'Party')).isLessThan(_top(tester, 'cake'));
    check(_left(tester, 'cake')).isGreaterThan(_left(tester, 'Party'));
    final header = tester.getTopLeft(find.text('1 checked item')).dy;
    final greyed = tester
        .getTopLeft(find.bySemanticsLabel(RegExp('^Parent of the item below')))
        .dy;
    check(_top(tester, 'cake')).isLessThan(header);
    check(header).isLessThan(greyed);
    check(greyed).isLessThan(_top(tester, 'balloons'));
    check(_left(tester, 'balloons')).isGreaterThan(_left(tester, 'Party'));
  });

  testWidgets('the greyed parent is no item of its own: one field for it', (
    tester,
  ) async {
    await _pump(tester);

    expect(find.widgetWithText(TextField, 'Party'), findsOneWidget);
  });
}

/// The editor over a fake answering the note with the recorded
/// checklist, and the format strip's question with the marks the core
/// answered over the same note's plain text.
Future<void> _pump(WidgetTester tester) async {
  final checklist = GoldenPath.read('checklist');
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Note() => checklist.reply('checklistNote'),
      Command_MarksOn() => checklist.reply('marksOnPlainText'),
      _ => const Reply.done(),
    },
  );
  await CoreHarness(
    core: core,
  ).pump(tester, (client) => NoteEditorScreen(core: client, noteId: 'note'));
}

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.widgetWithText(TextField, text)).dy;

double _left(WidgetTester tester, String text) =>
    tester.getTopLeft(find.widgetWithText(TextField, text)).dx;
