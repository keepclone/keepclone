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

void main() {
  group('the screen draws what the core answered', () {
    testWidgets('the title, the body and the labels are on it', (tester) async {
      final note = _Note(
        body: 'oat milk',
        title: 'Shopping',
        labels: const ['work', 'home'],
      );
      await _pump(tester, note);

      check(_titleField(tester).controller!.text).equals('Shopping');
      check(_bodyField(tester).controller!.text).equals('oat milk');
      expect(find.widgetWithText(ActionChip, 'work'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'home'), findsOneWidget);
    });

    testWidgets('an unlabelled note draws no chips', (tester) async {
      await _pump(tester, _Note(body: 'milk'));
      expect(find.byType(ActionChip), findsNothing);
    });

    testWidgets('the two fields carry their placeholders', (tester) async {
      await _pump(tester, _Note());
      expect(find.text('Title'), findsOneWidget);
      expect(find.text('Note'), findsOneWidget);
    });
  });

  testWidgets('a typed character reaches the core as an insert', (
    tester,
  ) async {
    final note = _Note(body: 'mil');
    await _pump(tester, note);

    await tester.enterText(find.byType(TextField).last, 'milk');
    await tester.pump();

    check(
      note.client.commands.whereType<Command_Edit>().last.operation,
    ).equals(const Operation.insertText(at: 3, text: 'k'));
  });

  testWidgets("the title's keyboard key hands the caret to the body's end", (
    tester,
  ) async {
    final note = _Note(body: 'oat milk', title: 'Shop');
    await _pump(tester, note);

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();

    check(_bodyField(tester).controller!.selection.baseOffset).equals(8);
  });

  group('the formatting strip replaces the bottom bar', () {
    testWidgets('the formatting control swaps it in', (tester) async {
      await _pump(tester, _Note(body: 'milk'));
      await tester.tap(find.byType(TextField).last);
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Formatting'));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Bold'), findsOneWidget);
      expect(find.bySemanticsLabel('Heading 1'), findsOneWidget);
      expect(find.bySemanticsLabel('Add'), findsNothing);
    });

    testWidgets('the close control swaps it back', (tester) async {
      await _pump(tester, _Note(body: 'milk'));
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Formatting'));
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Close formatting'));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Add'), findsOneWidget);
      expect(find.bySemanticsLabel('Bold'), findsNothing);
    });

    testWidgets('bold over a selection reaches the core as a mark', (
      tester,
    ) async {
      final note = _Note(body: 'oat milk');
      await _pump(tester, note);
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      _bodyField(tester).controller!.selection = const TextSelection(
        baseOffset: 4,
        extentOffset: 8,
      );
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Formatting'));
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Bold'));
      await tester.pumpAndSettle();

      check(
        note.client.commands.whereType<Command_Edit>().last.operation,
      ).equals(const Operation.toggleMark(at: 4, end: 8, mark: Mark.bold));
      check(_bodyField(tester).controller!.selection.start).equals(4);
      check(_bodyField(tester).controller!.selection.end).equals(8);
    });
  });

  group('undo and redo appear as a pair, and only when they can', () {
    testWidgets('a note with nothing to undo shows neither', (tester) async {
      await _pump(tester, _Note(body: 'milk'));
      expect(find.bySemanticsLabel('Undo'), findsNothing);
      expect(find.bySemanticsLabel('Redo'), findsNothing);
    });

    testWidgets('a note that can be undone shows both', (tester) async {
      await _pump(tester, _Note(body: 'milk', canUndo: true));
      expect(find.bySemanticsLabel('Undo'), findsOneWidget);
      expect(find.bySemanticsLabel('Redo'), findsOneWidget);
    });
  });

  group('a trashed note refuses edits and says so', () {
    testWidgets('a tap on the note answers with a way out', (tester) async {
      await _pump(tester, _Note(body: 'milk'), readOnly: true);

      await tester.tap(find.byType(TextField).last);
      await tester.pumpAndSettle();

      expect(find.text('Notes in Trash cannot be edited.'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Restore'), findsOneWidget);
    });

    testWidgets('the writing controls are greyed', (tester) async {
      await _pump(tester, _Note(body: 'milk', canUndo: true), readOnly: true);

      check(_button(tester, 'Pin').onPressed).isNull();
      check(_button(tester, 'Archive').onPressed).isNull();
      check(_button(tester, 'Formatting').onPressed).isNull();
      expect(find.bySemanticsLabel('Undo'), findsNothing);
    });

    testWidgets('its fields take no keyboard', (tester) async {
      await _pump(tester, _Note(body: 'milk'), readOnly: true);
      check(_bodyField(tester).readOnly).isTrue();
      check(_titleField(tester).readOnly).isTrue();
    });
  });

  group('backing out of a note this screen made', () {
    testWidgets('an empty one is discarded, and it says so', (tester) async {
      final note = _Note();
      await _pumpPushed(tester, note);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>().length).equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
    });

    testWidgets('one that was written to is kept, and says nothing', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.text('Empty note discarded'), findsNothing);
    });

    testWidgets('leaving closes the session', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(
        note.client.commands.whereType<Command_CloseNote>().length,
      ).equals(1);
    });
  });

  testWidgets('a hash under the caret offers to make the label first', (
    tester,
  ) async {
    final note = _Note(body: 'milk ')
      ..labelsOnFile = [const Label(id: 'l1', name: 'Workout', trashed: false)];
    await _pump(tester, note);

    await tester.tap(find.byType(TextField).last);
    await tester.pump();
    await tester.enterText(find.byType(TextField).last, 'milk #work');
    await tester.pumpAndSettle();

    expect(find.text('Create "work"'), findsOneWidget);
    expect(find.text('Workout'), findsOneWidget);
    final rows = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    check(rows.first.key).equals(const Key('create-label'));
  });

  group('the label sheet over the open note', () {
    testWidgets('a chip reads the one note and opens the sheet on it', (
      tester,
    ) async {
      final note = _Note(body: 'milk', labels: ['Work']);
      await _pump(tester, note);

      await tester.tap(find.widgetWithText(ActionChip, 'Work'));
      await tester.pumpAndSettle();

      final read = note.client.commands.whereType<Command_LabelsCarried>();
      check(read.single.noteIds).deepEquals([_noteId]);
      expect(find.text('Label note'), findsOneWidget);
      expect(find.widgetWithText(CheckboxListTile, 'Home'), findsOneWidget);
      expect(find.text('This is not built yet.'), findsNothing);
    });

    testWidgets("the more sheet's Labels opens the same sheet", (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      await _openLabelsFromTheMoreSheet(tester);

      final read = note.client.commands.whereType<Command_LabelsCarried>();
      check(read.single.noteIds).deepEquals([_noteId]);
      expect(find.text('Label note'), findsOneWidget);
      expect(find.widgetWithText(CheckboxListTile, 'Work'), findsOneWidget);
      expect(find.text('This is not built yet.'), findsNothing);
    });

    testWidgets('a tap in the sheet labels this note and no other', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _openLabelsFromTheMoreSheet(tester);

      await tester.tap(find.widgetWithText(CheckboxListTile, 'Home'));
      await tester.pumpAndSettle();

      final sent = note.client.commands.whereType<Command_AddLabel>();
      check(sent.single.noteId).equals(_noteId);
      check(sent.single.labelId).equals('l-home');
      check(note.client.commands.whereType<Command_RemoveLabel>()).isEmpty();
    });

    testWidgets('the chips follow a tap while the sheet is still open', (
      tester,
    ) async {
      final note = _Note(body: 'milk', labels: ['Work']);
      await _pump(tester, note);
      await tester.tap(find.widgetWithText(ActionChip, 'Work'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(CheckboxListTile, 'Home'));
      await tester.pumpAndSettle();

      expect(find.text('Label note'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'Home'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'Work'), findsOneWidget);
    });

    testWidgets('a trashed note offers no sheet, from a chip or the menu', (
      tester,
    ) async {
      final note = _Note(body: 'milk', labels: ['Work']);
      await _pump(tester, note, readOnly: true);

      await tester.tap(
        find.widgetWithText(ActionChip, 'Work'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_LabelsCarried>()).isEmpty();
      expect(find.text('Label note'), findsNothing);
      expect(find.text('Labels'), findsNothing);
    });

    testWidgets('two taps before the read answers open one sheet', (
      tester,
    ) async {
      final note = _Note(body: 'milk', labels: ['Work']);
      await _pump(tester, note);
      final chip = tester.widget<ActionChip>(
        find.widgetWithText(ActionChip, 'Work'),
      );

      chip.onPressed!();
      chip.onPressed!();
      await tester.pumpAndSettle();

      check(
        note.client.commands.whereType<Command_LabelsCarried>().length,
      ).equals(1);
      expect(find.text('Label note'), findsOneWidget);
    });

    testWidgets('a refused tap is said inside the sheet, counted', (
      tester,
    ) async {
      final note = _Note(body: 'milk')..refusesAddLabel = true;
      await _pump(tester, note);
      await _openLabelsFromTheMoreSheet(tester);

      await tester.tap(find.widgetWithText(CheckboxListTile, 'Home'));
      await tester.pumpAndSettle();

      expect(find.text('Label note'), findsOneWidget);
      expect(
        find.text('1 note could not be labelled. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a label made in the sheet is offered by the # picker '
        'at once', (tester) async {
      final note = _Note(body: 'milk #g');
      await _pump(tester, note);
      await _typeInTheBody(tester, 'milk #g');
      await _openLabelsFromTheMoreSheet(tester);

      await tester.enterText(
        find.byKey(const ValueKey('label-sheet-field')),
        'Gym',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create "Gym"'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.text('Label note'))).pop();
      await tester.pumpAndSettle();

      check(_bodyField(tester).controller!.text).equals('milk #g');
      expect(find.byKey(const Key('pick-made')), findsOneWidget);
    });

    testWidgets('a read that fails opens nothing and says so', (tester) async {
      final note = _Note(body: 'milk', labels: ['Work'])
        ..refusesLabelsCarried = true;
      await _pump(tester, note);

      await tester.tap(find.widgetWithText(ActionChip, 'Work'));
      await tester.pumpAndSettle();

      expect(find.text('Label note'), findsNothing);
      expect(
        find.text('The labels could not be read. Try again.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('a control that belongs to a later unit says so', (tester) async {
    await _pump(tester, _Note(body: 'milk'));

    await tester.tap(find.bySemanticsLabel('Colour'));
    await tester.pumpAndSettle();

    expect(find.text('This is not built yet.'), findsOneWidget);
  });
}

// -------------------------------------------------------------------

Future<void> _pump(
  WidgetTester tester,
  _Note note, {
  bool readOnly = false,
}) async {
  await CoreHarness(core: note.client).pump(
    tester,
    (core) => NoteEditorScreen(
      core: core,
      noteId: _noteId,
      readOnly: readOnly,
      justCreated: true,
    ),
  );
}

/// The editor on a route of its own, so backing out has somewhere to go
/// and the snackbar has somewhere to land.
Future<void> _pumpPushed(WidgetTester tester, _Note note) async {
  await tester.pumpWidget(
    MaterialApp(
      home: _Host(core: note.client, noteId: _noteId),
    ),
  );
  await tester.tap(find.text('write a note'));
  await tester.pumpAndSettle();
  addTearDown(note.client.close);
}

class _Host extends StatelessWidget {
  const _Host({required this.core, required this.noteId});

  final CoreClient core;
  final String noteId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => NoteEditorScreen(
                  core: core,
                  noteId: noteId,
                  justCreated: true,
                ),
              ),
            ),
            child: const Text('write a note'),
          ),
        ),
      ),
    );
  }
}

Future<void> _openLabelsFromTheMoreSheet(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('More'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Labels'));
  await tester.pumpAndSettle();
}

Future<void> _typeInTheBody(WidgetTester tester, String text) async {
  await tester.tap(find.byType(TextField).last);
  await tester.pump();
  await tester.enterText(find.byType(TextField).last, text);
  await tester.pumpAndSettle();
}

TextField _titleField(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).first;

TextField _bodyField(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).last;

IconButton _button(WidgetTester tester, String name) =>
    tester.widget<IconButton>(
      find.ancestor(
        of: find.bySemanticsLabel(name),
        matching: find.byType(IconButton),
      ),
    );

/// The note the core answers with, and the commands it took.
final class _Note {
  _Note({
    this.body = '',
    this.title = '',
    this.labels = const [],
    this.canUndo = false,
  }) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  final String body;
  final String title;
  final bool canUndo;

  /// The names the note carries, as the next `Note` read answers them;
  /// every `AddLabel` and `RemoveLabel` changes them.
  List<String> labels;

  List<Label> labelsOnFile = const [
    Label(id: 'l-work', name: 'Work', trashed: false),
    Label(id: 'l-home', name: 'Home', trashed: false),
  ];
  var refusesLabelsCarried = false;
  var refusesAddLabel = false;

  Reply _answer(Command command) => switch (command) {
    Command_Note() => Reply.noteRead(
      note: noteSaying(body, title: title, labels: labels, canUndo: canUndo),
    ),
    Command_Edit() => Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    ),
    Command_HoldCaret() => const Reply.caretHeld(anchorId: 1),
    Command_ResolveCaret() => const Reply.refused(
      failure: Failure.noSuchAnchor(anchorId: 1),
    ),
    Command_Labels() => Reply.labels(labels: labelsOnFile),
    Command_CreateLabel(:final name) => _made(name),
    Command_LabelsCarried() =>
      refusesLabelsCarried
          ? const Reply.refused(failure: Failure.internal(message: 'no'))
          : Reply.labelsCarried(labels: _carried()),
    Command_AddLabel(:final labelId) =>
      refusesAddLabel
          ? const Reply.refused(failure: Failure.noSuchNote(noteId: _noteId))
          : _label(labelId, on: true),
    Command_RemoveLabel(:final labelId) => _label(labelId, on: false),
    _ => const Reply.done(),
  };

  Reply _made(String name) {
    labelsOnFile = [
      ...labelsOnFile,
      Label(id: 'made', name: name, trashed: false),
    ];
    return const Reply.labelCreated(labelId: 'made');
  }

  /// One note, so every label is on all of it or none of it.
  List<CarriedLabel> _carried() => [
    for (final label in labelsOnFile)
      CarriedLabel(
        id: label.id,
        name: label.name,
        coverage: labels.contains(label.name)
            ? LabelCoverage.all
            : LabelCoverage.none,
      ),
  ];

  /// Puts the label on or takes it off, and raises what the core
  /// raises for a write on a note an editor holds open: a local
  /// `NoteChanged` carrying the id of the command that wrote it.
  Reply _label(String labelId, {required bool on}) {
    final name = labelsOnFile.firstWhere((label) => label.id == labelId).name;
    labels = on
        ? [...labels, name]
        : [
            for (final label in labels)
              if (label != name) label,
          ];
    client.raisesNext.add(
      CoreEvent.noteChanged(
        noteId: _noteId,
        origin: Origin.local(commandId: client.commands.length),
      ),
    );
    return const Reply.done();
  }
}
