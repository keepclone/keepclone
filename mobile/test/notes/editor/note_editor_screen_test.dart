import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:logging/logging.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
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
      await _pump(tester, _Note(body: 'milk', trashedAt: 1));

      await tester.tap(find.byType(TextField).last);
      await tester.pumpAndSettle();

      expect(find.text('Notes in Trash cannot be edited.'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Restore'), findsOneWidget);
    });

    testWidgets('the writing controls are greyed', (tester) async {
      await _pump(tester, _Note(body: 'milk', canUndo: true, trashedAt: 1));

      check(_button(tester, 'Pin').onPressed).isNull();
      check(_button(tester, 'Archive').onPressed).isNull();
      check(_button(tester, 'Formatting').onPressed).isNull();
      expect(find.bySemanticsLabel('Undo'), findsNothing);
    });

    testWidgets('its fields take no keyboard', (tester) async {
      await _pump(tester, _Note(body: 'milk', trashedAt: 1));
      check(_bodyField(tester).readOnly).isTrue();
      check(_titleField(tester).readOnly).isTrue();
    });

    testWidgets("the sentence's Restore puts the note back and keeps it "
        'open', (tester) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      await _pump(tester, note);
      await tester.tap(find.byType(TextField).last);
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(SnackBarAction, 'Restore'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Restore>()).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      check(_bodyField(tester).readOnly).isFalse();
    });

    testWidgets("the more sheet's Restore puts the note back and leaves", (
      tester,
    ) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      await _pumpPushed(tester, note);

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Restore'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Restore>()).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsNothing);
    });
  });

  group('a note that could not be read', () {
    testWidgets('says so in place of the note', (tester) async {
      await _pump(tester, _Note(body: 'milk')..failsReads = 1);

      expect(find.text(_couldNotOpen), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('is read again by Try again, and then edits', (tester) async {
      await _pump(tester, _Note(body: 'milk')..failsReads = 1);

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(find.text(_couldNotOpen), findsNothing);
      check(_bodyField(tester).controller!.text).equals('milk');
      check(_bodyField(tester).readOnly).isFalse();
    });
  });

  group('a note the core no longer reads locks in place and says why', () {
    testWidgets('a read refused as a fault locks the fields and says so once, '
        'and again on a greyed control', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      await _lockElsewhere(tester, note);

      check(_bodyField(tester).readOnly).isTrue();
      check(_titleField(tester).readOnly).isTrue();
      expect(find.text(_cannotBeRead), findsOneWidget);

      await _outlastTheSnackBar(tester);
      expect(find.text(_cannotBeRead), findsNothing);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();
      expect(find.text(_cannotBeRead), findsOneWidget);
      check(note.readRefusalsLeft).equals(19);
    });

    testWidgets('a tap on the locked note says it again', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _lockElsewhere(tester, note);
      await _outlastTheSnackBar(tester);

      await tester.tap(find.byType(TextField).last);
      await tester.pumpAndSettle();

      expect(find.text(_cannotBeRead), findsOneWidget);
    });

    testWidgets('the lock takes the focus and closes the formatting strip', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Formatting'));
      await tester.pumpAndSettle();

      await _lockElsewhere(tester, note);

      check(_bodyField(tester).focusNode!.hasFocus).isFalse();
      expect(find.bySemanticsLabel('Bold'), findsNothing);
      expect(find.bySemanticsLabel('Add'), findsOneWidget);
    });

    testWidgets('More on the locked note is greyed: a tap says the lock, '
        'opens no sheet and reads nothing', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _lockElsewhere(tester, note);
      await _outlastTheSnackBar(tester);
      final reads = _reads(note);

      await _openTheMoreSheet(tester);

      check(_button(tester, 'More').onPressed).isNull();
      expect(find.text(_cannotBeRead), findsOneWidget);
      expect(find.byType(BottomSheet, skipOffstage: false), findsNothing);
      check(_reads(note)).equals(reads);
    });

    testWidgets('a More tap whose read was out when a lock landed opens no '
        "sheet over the lock's sentence", (tester) async {
      final note = _Note(body: 'milk');
      final gate = WithholdingCore(note.client);
      await _pumpPushed(tester, note, core: gate);
      gate.withholds = (command) => command is Command_Note;
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pump();

      gate.withholds = WithholdingCore.nothing;
      await _lockElsewhere(tester, note);
      gate.release();
      await tester.pumpAndSettle();

      expect(find.text(_cannotBeRead).hitTestable(), findsOneWidget);
      expect(find.byType(BottomSheet, skipOffstage: false), findsNothing);
    });

    testWidgets("on a note whose first read was refused, the more sheet's "
        'Delete says the lock, and asks and trashes nothing', (tester) async {
      final note = _Note(body: 'milk')..refusesEveryRead(_fault);
      await _pumpPushed(tester, note);
      expect(find.text(_couldNotOpen), findsOneWidget);

      await _deleteFromTheMoreSheet(tester);

      expect(find.text('Delete note?'), findsNothing);
      expect(find.text(_cannotBeRead), findsOneWidget);
      check(note.client.commands.whereType<Command_TrashWindow>()).isEmpty();
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.byType(NoteEditorScreen), findsOneWidget);
    });

    testWidgets("on a note whose first read was refused, the more sheet's "
        'Labels says the lock and opens no label sheet', (tester) async {
      final note = _Note(body: 'milk')..refusesEveryRead(_fault);
      await _pump(tester, note);
      expect(find.text(_couldNotOpen), findsOneWidget);

      await _openLabelsFromTheMoreSheet(tester);

      expect(find.text('Label note'), findsNothing);
      expect(find.text(_cannotBeRead), findsOneWidget);
      check(note.client.commands.whereType<Command_LabelsCarried>()).isEmpty();
      check(_labelWrites(note)).isEmpty();
    });

    testWidgets('the colour sheet open when the lock lands closes, and the '
        'sentence is said where it can be seen', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await tester.tap(find.bySemanticsLabel('Colour'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Sand'), findsOneWidget);

      await _lockElsewhere(tester, note);

      expect(find.text(_cannotBeRead).hitTestable(), findsOneWidget);
      expect(find.byTooltip('Sand', skipOffstage: false), findsNothing);
      await _tapIfStillUp(tester, find.byTooltip('Sand'));
      check(note.client.commands.whereType<Command_SetColour>()).isEmpty();
      check(note.readRefusalsLeft).equals(19);
    });

    testWidgets('the label sheet open when the lock lands closes, and no '
        'label is written after it', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _openLabelsFromTheMoreSheet(tester);
      expect(find.text('Label note'), findsOneWidget);

      await _lockElsewhere(tester, note);
      await _tapIfStillUp(
        tester,
        find.widgetWithText(CheckboxListTile, 'Home'),
      );

      check(_labelWrites(note)).isEmpty();
      expect(find.text('Label note', skipOffstage: false), findsNothing);
      expect(find.text(_cannotBeRead).hitTestable(), findsOneWidget);
    });

    testWidgets('a sheet open when the account closes closes the same way, '
        'and the signed-out sentence is said', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _openLabelsFromTheMoreSheet(tester);
      expect(find.text('Label note'), findsOneWidget);

      note.closeTheAccount();
      note.client.raise(_remoteChange);
      await tester.pumpAndSettle();
      await _tapIfStillUp(
        tester,
        find.widgetWithText(CheckboxListTile, 'Home'),
      );

      expect(find.text('Label note', skipOffstage: false), findsNothing);
      expect(find.text(_signedOut).hitTestable(), findsOneWidget);
      check(_labelWrites(note)).isEmpty();
    });

    testWidgets('a lock with nothing open over the editor closes nothing', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);

      await _lockElsewhere(tester, note);

      expect(find.byType(NoteEditorScreen), findsOneWidget);
      expect(find.text(_cannotBeRead), findsOneWidget);
      expect(find.text('write a note', skipOffstage: false), findsOneWidget);
    });

    testWidgets('a keystroke refused because the account closed says the '
        'account, and that the keystroke was lost', (tester) async {
      final note = _Note(body: 'mil');
      await _pump(tester, note);

      note
        ..refusesTheNextEdit = const Failure.noAccount()
        ..refusesEveryRead(const Failure.noAccount());
      await tester.enterText(find.byType(TextField).last, 'milk');
      await tester.pumpAndSettle();

      expect(
        find.text(
          'This device is no longer signed in, so this note cannot be '
          'edited. What you typed last could not be kept.',
        ),
        findsOneWidget,
      );
      check(_bodyField(tester).readOnly).isTrue();
    });

    testWidgets('a first read refused as a fault says it could not be '
        'opened, and Try again draws it', (tester) async {
      final note = _Note(body: 'milk')..refusesEveryRead(_fault);
      await _pump(tester, note);

      expect(find.text(_couldNotOpen), findsOneWidget);
      expect(find.text(_cannotBeRead), findsNothing);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();
      expect(find.text(_cannotBeRead), findsNothing);

      note.readRefusalsLeft = 0;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      check(_bodyField(tester).controller!.text).equals('milk');
      check(_bodyField(tester).readOnly).isFalse();
    });

    testWidgets('back from the locked note leaves, closing the session '
        'once', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _lockElsewhere(tester, note);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      check(
        note.client.commands.whereType<Command_CloseNote>().length,
      ).equals(1);
    });
  });

  group('typing the note moved under is said, and handed over', () {
    testWidgets('the sentence is said, the field shows the note, nothing is '
        'sent into it, and Copy puts what was typed on the clipboard', (
      tester,
    ) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      final edits = await _focusTheBody(tester, note);
      // A fork reset under the typing: the view is retired, and the
      // note is the other device's.
      note
        ..refusesTheNextEdit = _viewRetired
        ..body = 'Call the plumber';

      await tester.enterText(find.byType(TextField).last, 'Buy milk an');
      await tester.pumpAndSettle();

      expect(find.text(_couldNotBePlaced), findsOneWidget);
      check(_bodyField(tester).controller!.text).equals('Call the plumber');
      check(_editsSince(note, edits)).equals(1);
      await tester.tap(find.text('Copy'));
      await tester.pump();
      check(copied).deepEquals([' an']);
    });

    testWidgets('a burst that only deleted is said without Copy', (
      tester,
    ) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      await _focusTheBody(tester, note);
      note
        ..refusesTheNextEdit = _viewRetired
        ..body = 'Call the plumber';

      await tester.enterText(find.byType(TextField).last, 'Buy mil');
      await tester.pumpAndSettle();

      expect(find.text(_couldNotBePlaced), findsOneWidget);
      expect(find.text('Copy'), findsNothing);
    });

    testWidgets('a note the burst moved under into the trash says the '
        "trash's sentence, not this one", (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      await _focusTheBody(tester, note);
      note
        ..refusesTheNextEdit = _viewRetired
        ..body = 'Call the plumber'
        ..trashedAt = 1;

      await tester.enterText(find.byType(TextField).last, 'Buy milk!');
      await tester.pumpAndSettle();

      expect(find.text('This note was moved to Trash.'), findsOneWidget);
      expect(find.text(_couldNotBePlaced), findsNothing);
    });

    testWidgets('the trash said after it leaves the offer, and Copy still '
        'hands the typing over', (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      await _offersWhatWasTyped(tester, note);

      await _trashElsewhere(tester, note);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      expect(find.text('This note was moved to Trash.'), findsOneWidget);
      check(copied).deepEquals([' an']);
    });

    testWidgets('the lock said after it leaves the offer, and Copy still '
        'hands the typing over', (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      await _offersWhatWasTyped(tester, note);

      await _lockElsewhere(tester, note);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      expect(find.text(_cannotBeRead), findsOneWidget);
      check(copied).deepEquals([' an']);
    });

    testWidgets('the offer stays over the screen beneath once the editor '
        'closes, and Copy there hands the typing over', (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pumpPushed(tester, note);
      final copied = _clipboardOf(tester);
      await _offersWhatWasTyped(tester, note);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text(_couldNotBePlaced), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      check(copied).deepEquals([' an']);
    });

    testWidgets('Copy hands the typing over and the offer goes', (
      tester,
    ) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      await _offersWhatWasTyped(tester, note);

      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      check(copied).deepEquals([' an']);
      expect(find.text(_couldNotBePlaced), findsNothing);
    });

    testWidgets('Dismiss takes the offer away and copies nothing', (
      tester,
    ) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      await _offersWhatWasTyped(tester, note);

      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();

      check(copied).isEmpty();
      expect(find.text(_couldNotBePlaced), findsNothing);
    });

    testWidgets('a second offer waits behind the first, and Copy of the '
        'first leaves it', (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      await _offersWhatWasTyped(tester, note);
      await _offersMoreThatWasTyped(tester, note);

      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      check(copied).deepEquals([' an', '!']);
      expect(find.text(_couldNotBePlaced), findsNothing);
    });

    testWidgets('a second offer waits behind the first, and Dismiss of the '
        'first leaves it', (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      await _offersWhatWasTyped(tester, note);
      await _offersMoreThatWasTyped(tester, note);

      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      check(copied).deepEquals(['!']);
      expect(find.text(_couldNotBePlaced), findsNothing);
    });

    testWidgets('a Copy the clipboard answers after Dismiss has closed its '
        'offer leaves the second offer', (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester, answersAfter: _aSecond);
      await _offersWhatWasTyped(tester, note);
      await _offersMoreThatWasTyped(tester, note);

      await tester.tap(find.text('Copy'));
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      await tester.pump(_aSecond);
      await tester.pumpAndSettle();

      check(copied).deepEquals([' an']);
      expect(find.text(_couldNotBePlaced), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pump(_aSecond);
      await tester.pumpAndSettle();
      check(copied).deepEquals([' an', '!']);
    });

    testWidgets('a clipboard that refuses the typing leaves the offer, and '
        'Copy again hands it over', (tester) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardRefusingOnce(tester);
      await _offersWhatWasTyped(tester, note);

      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(find.text(_couldNotBePlaced), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      check(copied).deepEquals([' an']);
      expect(find.text(_couldNotBePlaced), findsNothing);
    });
  });

  group('typing a core refuses again for the view it handed over, the '
      'note unmoved, is said without saying the note changed', () {
    testWidgets('only that it could not be placed is said, nothing is sent '
        'a third time, and Copy puts what was typed on the clipboard', (
      tester,
    ) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      final copied = _clipboardOf(tester);
      final edits = await _focusTheBody(tester, note);
      _refusesItsOwnView(note);

      await tester.enterText(find.byType(TextField).last, 'Buy milk an');
      await tester.pumpAndSettle();

      expect(find.text(_typingNotPlaced), findsOneWidget);
      expect(find.textContaining('changed'), findsNothing);
      check(_bodyField(tester).controller!.text).equals('Buy milk');
      check(_editsSince(note, edits)).equals(2);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      check(copied).deepEquals([' an']);
      expect(find.text(_typingNotPlaced), findsNothing);
    });

    testWidgets('a burst that only deleted is said without Copy', (
      tester,
    ) async {
      final note = _Note(body: 'Buy milk');
      await _pump(tester, note);
      await _focusTheBody(tester, note);
      _refusesItsOwnView(note);

      await tester.enterText(find.byType(TextField).last, 'Buy mil');
      await tester.pumpAndSettle();

      expect(find.text(_typingNotPlaced), findsOneWidget);
      expect(find.textContaining('changed'), findsNothing);
      expect(find.text('Copy'), findsNothing);
    });
  });

  group('a core that stops under the drawn note locks it and says why', () {
    testWidgets('a character typed says so once, with the character lost, '
        'and lets go of the field', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Formatting'));
      await tester.pumpAndSettle();

      note.stops = _everyCommand;
      await tester.enterText(find.byType(TextField).last, 'milk!');
      await tester.pumpAndSettle();

      expect(find.text(_coreStoppedActLost), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
      check(_titleField(tester).readOnly).isTrue();
      check(_bodyField(tester).focusNode!.hasFocus).isFalse();
      expect(find.bySemanticsLabel('Bold'), findsNothing);
    });

    testWidgets("another device's edit says so without a lost character", (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      note.stops = _everyCommand;
      note.client.raise(_remoteChange);
      await tester.pumpAndSettle();

      expect(find.text(_coreStopped), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
    });

    testWidgets('a pin says so, with the pin lost, and throws nothing', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      note.stops = _everyCommand;
      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      expect(find.text(_coreStoppedActLost), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
    });

    testWidgets('a tap on the locked note and on a greyed pill says it '
        'again', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      note.stops = _everyCommand;
      note.client.raise(_remoteChange);
      await tester.pumpAndSettle();
      await _outlastTheSnackBar(tester);

      await tester.tap(find.byType(TextField).last);
      await tester.pumpAndSettle();
      expect(find.text(_coreStopped), findsOneWidget);
      await _outlastTheSnackBar(tester);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      expect(find.text(_coreStopped), findsOneWidget);
    });

    testWidgets('a caret hold that meets it first says so, with nothing '
        'lost, and the note takes no more', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      note.stops = (command) => command is Command_HoldCaret;
      await _typeInTheBody(tester, 'milk!');

      expect(find.text(_coreStopped), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
    });

    testWidgets("a More tap whose stamp read meets it opens no sheet over "
        "the lock's sentence", (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      note.stops = _everyCommand;
      await _openTheMoreSheet(tester);

      expect(find.text(_coreStopped), findsOneWidget);
      expect(find.byType(BottomSheet, skipOffstage: false), findsNothing);
      expect(find.text('Delete', skipOffstage: false), findsNothing);
      check(_bodyField(tester).readOnly).isTrue();
    });

    testWidgets("a pin that meets it while another device's edit is being "
        'read stays locked once that read answers', (tester) async {
      final note = _Note(body: 'milk');
      final gate = WithholdingCore(note.client);
      await _pumpPushed(tester, note, core: gate);
      gate.withholds = (command) => command is Command_Note;
      note.body = 'milk and eggs';
      note.client.raise(_remoteChange);
      await tester.pump();
      // Stands for a pin the core answers with what a pin cannot have
      // (CoreAnsweredOtherwise), after which the read's caret still
      // answers: one command kind stops, and the rest answer.
      note.stops = (command) => command is Command_SetPinned;
      await tester.tap(find.byTooltip('Pin'));
      await tester.pump();

      gate.release();
      await tester.pumpAndSettle();
      final edits = _editsSince(note, 0);
      await tester.enterText(find.byType(TextField).last, 'milk!');
      await tester.pumpAndSettle();

      expect(find.text(_coreStoppedActLost), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
      check(_bodyField(tester).controller!.text).equals('milk');
      check(_editsSince(note, edits)).equals(0);
    });
  });

  group('a way out the core does not answer leaves on its first use', () {
    testWidgets('back leaves at once, says nothing, and sends CloseNote '
        'once', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      note.stops = _everyCommand;
      final before = note.client.commands.length;

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      check(
        note.client.commands.skip(before).whereType<Command_CloseNote>(),
      ).length.equals(1);
    });

    testWidgets('back on a wordless new note leaves, and does not say it '
        'was discarded', (tester) async {
      final note = _Note();
      await _pumpPushed(tester, note);
      note.stops = _everyCommand;

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('Empty note discarded'), findsNothing);
    });

    testWidgets('Delete forever leaves on the first tap, and the screen '
        'beneath says the note was not deleted', (tester) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      await _pumpPushed(tester, note);
      await _openTheMoreSheet(tester);
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();
      note.stops = _everyCommand;

      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(find.text(_notDeleted), findsOneWidget);
    });

    testWidgets("the more sheet's Restore leaves, and the screen beneath "
        "says the note was not restored, not the lock's sentence", (
      tester,
    ) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      await _pumpPushed(tester, note);
      await _openTheMoreSheet(tester);
      note.stops = _everyCommand;

      await tester.tap(find.widgetWithText(ListTile, 'Restore'));
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text(_notRestored), findsOneWidget);
      expect(find.textContaining(_coreStopped), findsNothing);
    });

    testWidgets('Delete whose Trash gets no answer leaves, and the screen '
        'beneath says the note was not moved, with no Undo', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _deleteFromTheMoreSheet(tester);
      note.stops = _everyCommand;

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text(_notMovedToTrash), findsOneWidget);
      expect(find.text(_trashNotice), findsNothing);
      expect(find.text('Undo'), findsNothing);
    });

    testWidgets('Delete whose window read gets no answer stays, asks '
        'nothing, says the core sentence with no Try again, and logs it', (
      tester,
    ) async {
      final severe = <LogRecord>[];
      final listening = Logger.root.onRecord.listen((record) {
        if (record.loggerName == 'NoteEditorScreen' &&
            record.level == Level.SEVERE) {
          severe.add(record);
        }
      });
      addTearDown(listening.cancel);
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _openTheMoreSheet(tester);
      note.stops = _everyCommand;

      await tester.tap(find.widgetWithText(ListTile, 'Delete'));
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsOneWidget);
      expect(find.text('Delete note?'), findsNothing);
      expect(find.text(_notMovedToTrash), findsOneWidget);
      expect(find.textContaining('Try again'), findsNothing);
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      check(severe).length.equals(1);
      check(severe.single.error).isA<CoreUnavailable>();
    });
  });

  group('a note the core could not save locks in place and says why', () {
    testWidgets('a character the core would not store says so once, with '
        'the character lost, and the field keeps it', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _focusTheBody(tester, note);

      note.refusesTheNextEdit = _fault;
      await tester.enterText(find.byType(TextField).last, 'milk!');
      await tester.pumpAndSettle();

      expect(find.text(_couldNotBeSavedActLost), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
      check(_titleField(tester).readOnly).isTrue();
      check(_bodyField(tester).focusNode!.hasFocus).isFalse();
      check(_bodyField(tester).controller!.text).equals('milk!');
    });

    testWidgets('a tap on the locked note and on a greyed control says it '
        'again', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _focusTheBody(tester, note);
      note.refusesTheNextEdit = _fault;
      await tester.enterText(find.byType(TextField).last, 'milk!');
      await tester.pumpAndSettle();
      await _outlastTheSnackBar(tester);

      await tester.tap(find.byType(TextField).last);
      await tester.pumpAndSettle();
      expect(find.text(_couldNotBeSavedActLost), findsOneWidget);
      await _outlastTheSnackBar(tester);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      expect(find.text(_couldNotBeSavedActLost), findsOneWidget);
    });

    testWidgets('a caret move the core would not store says so without a '
        'lost character', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _focusTheBody(tester, note);

      note.refusesTheNextEdit = _fault;
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'milk',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(_couldNotBeSaved), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
    });
  });

  group('a note trashed on another device locks in place', () {
    testWidgets('the fields refuse input and let go of the focus', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await tester.tap(find.byType(TextField).last);
      await tester.pump();

      await _trashElsewhere(tester, note);

      check(_bodyField(tester).readOnly).isTrue();
      check(_titleField(tester).readOnly).isTrue();
      check(_bodyField(tester).focusNode!.hasFocus).isFalse();
    });

    testWidgets("the more sheet becomes the trash's", (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      await _trashElsewhere(tester, note);
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ListTile, 'Restore'), findsOneWidget);
      expect(find.text('Delete forever'), findsOneWidget);
      expect(find.text('Labels'), findsNothing);
    });

    testWidgets('the formatting strip closes', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Formatting'));
      await tester.pumpAndSettle();

      await _trashElsewhere(tester, note);

      expect(find.bySemanticsLabel('Bold'), findsNothing);
      expect(find.bySemanticsLabel('Add'), findsOneWidget);
    });

    testWidgets('the formatting strip stays closed once the note is back', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Formatting'));
      await tester.pumpAndSettle();
      await _trashElsewhere(tester, note);

      note.trashedAt = null;
      note.client.raise(_remoteChange);
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Bold'), findsNothing);
    });

    testWidgets('the flip is said once', (tester) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);

      await _trashElsewhere(tester, note);
      expect(find.text(_movedToTrash), findsOneWidget);
      _messenger(tester).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      await _trashElsewhere(tester, note);

      expect(find.text(_movedToTrash), findsNothing);
    });

    testWidgets('the colour sheet open when the trash lands closes, the '
        'sentence is said where it can be seen, and no colour is sent', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await tester.tap(find.bySemanticsLabel('Colour'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Sand'), findsOneWidget);

      await _trashElsewhere(tester, note);
      await _tapIfStillUp(tester, find.byTooltip('Sand'));

      expect(find.byTooltip('Sand', skipOffstage: false), findsNothing);
      expect(find.text(_movedToTrash).hitTestable(), findsOneWidget);
      check(note.client.commands.whereType<Command_SetColour>()).isEmpty();
    });

    testWidgets('a trash with nothing open over the editor closes nothing', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);

      await _trashElsewhere(tester, note);

      expect(find.byType(NoteEditorScreen), findsOneWidget);
      expect(find.text(_movedToTrash), findsOneWidget);
      expect(find.text('write a note', skipOffstage: false), findsOneWidget);
    });

    testWidgets('a note opened in the trash says nothing about moving', (
      tester,
    ) async {
      await _pump(tester, _Note(body: 'milk', trashedAt: 1));
      expect(find.text(_movedToTrash), findsNothing);
    });

    testWidgets('its Restore puts the note back and keeps it open', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _trashElsewhere(tester, note);

      await tester.tap(find.widgetWithText(SnackBarAction, 'Restore'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Restore>()).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      check(_bodyField(tester).readOnly).isFalse();
    });

    testWidgets('a restore on another device makes it editable again', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pump(tester, note);
      await _trashElsewhere(tester, note);

      note.trashedAt = null;
      note.client.raise(_remoteChange);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();

      check(_bodyField(tester).readOnly).isFalse();
      expect(find.text('Labels'), findsOneWidget);
      expect(find.text('Delete forever'), findsNothing);
    });

    testWidgets('a word the keyboard holds open does not hold the lock '
        'back: the fields lock, the keyboard goes and the word ends', (
      tester,
    ) async {
      final note = _Note(body: 'Wond');
      await _pump(tester, note);
      await _composes(tester, 'Wond', const TextRange(start: 0, end: 4));

      await _trashElsewhere(tester, note);

      check(_bodyField(tester).readOnly).isTrue();
      check(_bodyField(tester).focusNode!.hasFocus).isFalse();
      check(_bodyField(tester).controller!.value.text).equals('Wond');
      check(
        _bodyField(tester).controller!.value.composing,
      ).equals(TextRange.empty);
      expect(find.text(_movedToTrash), findsOneWidget);
    });
  });

  group('before the note is read', () {
    testWidgets('a note opened in the trash is locked from the first frame, '
        'without a word', (tester) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      final gate = WithholdingCore(
        note.client,
        withholds: (command) => command is Command_Note,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: NoteEditorScreen(core: gate, noteId: _noteId),
        ),
      );
      addTearDown(note.client.close);

      check(_bodyField(tester).readOnly).isTrue();
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      expect(find.text(_cannotBeEdited), findsNothing);

      gate.release();
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      expect(find.text('Delete forever'), findsOneWidget);
    });

    testWidgets('a note this screen made raises the keyboard once read', (
      tester,
    ) async {
      await _pump(tester, _Note());

      check(_bodyField(tester).focusNode!.hasFocus).isTrue();
      check(tester.testTextInput.isVisible).isTrue();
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

    testWidgets('an empty one whose trash is refused leaves, and says '
        'nothing', (tester) async {
      final note = _Note()..refusesTrash = _fault;
      await _pumpPushed(tester, note);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('Empty note discarded'), findsNothing);
    });

    testWidgets('one that could not be opened is discarded unread, and it '
        'says so', (tester) async {
      final note = _Note()..refusesEveryRead(_fault);
      await _pumpPushed(tester, note);
      expect(find.text(_couldNotOpen), findsOneWidget);
      final reads = note.client.commands.whereType<Command_Note>().length;

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      check(
        note.client.commands.whereType<Command_Note>(),
      ).length.equals(reads);
      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('Empty note discarded'), findsOneWidget);
    });

    testWidgets('one that could not be opened, its trash refused as the '
        'account closed, leaves and says nothing more', (tester) async {
      final note = _Note()
        ..refusesEveryRead(const Failure.noAccount())
        ..refusesTrash = const Failure.noAccount();
      await _pumpPushed(tester, note);
      expect(find.text(_couldNotOpen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsNothing);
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

    testWidgets('an empty one, back pressed twice and its read answered '
        'once the editor is gone: one trash, and it still says so', (
      tester,
    ) async {
      final note = _Note();
      final gate = WithholdingCore(note.client);
      final pops = _Pops();
      await _pumpPushed(tester, note, core: gate, pops: pops);
      gate.withholds = (command) => command is Command_Note;

      await _pressBackTwice(tester);
      await tester.pumpAndSettle();
      expect(find.byType(NoteEditorScreen), findsNothing);
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      gate.release();
      await tester.pumpAndSettle();

      check(pops.count).equals(1);
      expect(find.text('write a note'), findsOneWidget);
      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      check(
        note.client.commands.whereType<Command_CloseNote>(),
      ).length.equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
    });

    testWidgets('an empty one, back pressed twice and its read answered '
        'while the editor slides out: one pop, and it says so', (tester) async {
      final note = _Note();
      final gate = WithholdingCore(note.client);
      final pops = _Pops();
      await _pumpPushed(tester, note, core: gate, pops: pops);
      gate.withholds = (command) => command is Command_Note;

      await _pressBackTwice(tester);
      check(pops.count).equals(1);
      gate.release();
      await tester.pumpAndSettle();

      check(pops.count).equals(1);
      expect(find.text('write a note'), findsOneWidget);
      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      check(
        note.client.commands.whereType<Command_CloseNote>(),
      ).length.equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
    });

    testWidgets('one whose words only the core holds, back pressed twice '
        'while its read is out: kept, and nothing said', (tester) async {
      final note = _Note();
      final gate = WithholdingCore(note.client);
      final pops = _Pops();
      await _pumpPushed(tester, note, core: gate, pops: pops);
      note.body = 'milk';
      gate.withholds = (command) => command is Command_Note;

      await _pressBackTwice(tester);
      gate.release();
      await tester.pumpAndSettle();

      check(pops.count).equals(1);
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      check(
        note.client.commands.whereType<Command_CloseNote>(),
      ).length.equals(1);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  testWidgets('a hash under the caret offers to make the label first', (
    tester,
  ) async {
    final note = _Note(body: 'milk ')
      ..labelsOnFile = [
        const Label(id: 'l1', name: 'Workout', trashed: false, aliases: []),
      ];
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

      check(note.client.commands.whereType<Command_ActOnNotes>()).deepEquals([
        const Command.actOnNotes(
          noteIds: [_noteId],
          action: NoteAction.addLabel(labelId: 'l-home'),
        ),
      ]);
      check(note.client.commands.whereType<Command_AddLabel>()).isEmpty();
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
      final note = _Note(body: 'milk', labels: ['Work'], trashedAt: 1);
      await _pump(tester, note);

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

    testWidgets('a read that fails replaces the sentence on screen at '
        'once', (tester) async {
      final note = _Note(body: 'milk', labels: ['Work'])
        ..refusesLabelsCarried = true;
      await _pump(tester, note);
      // The app's messenger is shared with the list, whose sentence can
      // still be up while the editor is open.
      ScaffoldMessenger.of(
        tester.element(find.byType(NoteEditorScreen)),
      ).showSnackBar(const SnackBar(content: Text('said before')));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(ActionChip, 'Work'));
      await tester.pumpAndSettle();

      expect(find.text('said before'), findsNothing);
      expect(
        find.text('The labels could not be read. Try again.'),
        findsOneWidget,
      );
    });
  });

  group('another device\'s edit is drawn while the keyboard composes', () {
    testWidgets('an edit before the composed word shifts it, the word still '
        'composing and the caret on its character', (tester) async {
      final note = _Note(body: 'Wond');
      await _pump(tester, note);
      await _composes(tester, 'Wond', const TextRange(start: 0, end: 4));

      note
        ..body = 'REMOTE Wond'
        ..resolvesTo = 11;
      await _raiseRemote(tester, note);

      check(_bodyField(tester).controller!.value).equals(
        const TextEditingValue(
          text: 'REMOTE Wond',
          selection: TextSelection.collapsed(offset: 11),
          composing: TextRange(start: 7, end: 11),
        ),
      );
    });

    testWidgets('an edit after the composed word leaves the word and the '
        'caret where they were', (tester) async {
      final note = _Note(body: 'Wond');
      await _pump(tester, note);
      await _composes(tester, 'Wond', const TextRange(start: 0, end: 4));

      note
        ..body = 'Wond REMOTE'
        ..resolvesTo = 4;
      await _raiseRemote(tester, note);

      check(_bodyField(tester).controller!.value).equals(
        const TextEditingValue(
          text: 'Wond REMOTE',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 0, end: 4),
        ),
      );
    });

    testWidgets('letters landing right after the composed word leave it '
        'composing, and the caret before them', (tester) async {
      final note = _Note(body: 'Wond');
      await _pump(tester, note);
      await _composes(tester, 'Wond', const TextRange(start: 0, end: 4));

      note
        ..body = 'WondREMOTE'
        ..resolvesTo = 4;
      await _raiseRemote(tester, note);

      check(_bodyField(tester).controller!.value).equals(
        const TextEditingValue(
          text: 'WondREMOTE',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 0, end: 4),
        ),
      );
    });

    testWidgets('a region the caret no longer touches is cleared, where the '
        'same word twice lets the change be read on either side of it', (
      tester,
    ) async {
      final note = _Note(body: 'Wond Wond');
      await _pump(tester, note);
      await _composes(tester, 'Wond Wond', const TextRange(start: 5, end: 9));

      note
        ..body = 'Wond Wond Wond'
        ..resolvesTo = 14;
      await _raiseRemote(tester, note);

      check(_bodyField(tester).controller!.value).equals(
        const TextEditingValue(
          text: 'Wond Wond Wond',
          selection: TextSelection.collapsed(offset: 14),
        ),
      );
    });

    testWidgets('with no anchor to spend, the caret follows the change and '
        'stays inside the shifted word', (tester) async {
      final note = _Note(body: 'Wond');
      await _pump(tester, note);
      await _composes(tester, 'Wond', const TextRange(start: 0, end: 4));

      note
        ..body = 'REMOTE Wond'
        ..resolvesTo = null;
      await _raiseRemote(tester, note);

      check(_bodyField(tester).controller!.value).equals(
        const TextEditingValue(
          text: 'REMOTE Wond',
          selection: TextSelection.collapsed(offset: 11),
          composing: TextRange(start: 7, end: 11),
        ),
      );
    });

    testWidgets('no value written changes the open region\'s length or '
        'characters, which is what restarts the input method', (tester) async {
      final note = _Note(body: 'Wond');
      await _pump(tester, note);
      await _composes(tester, 'Wond', const TextRange(start: 0, end: 4));
      tester.testTextInput.log.clear();

      note
        ..body = 'REMOTE Wond'
        ..resolvesTo = 11;
      await _raiseRemote(tester, note);
      note.body = 'REMOTE Wond, then more';
      await _raiseRemote(tester, note);

      final written = _written(tester);
      check(written).length.equals(2);
      var known = const TextEditingValue(
        text: 'Wond',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      );
      for (final value in written) {
        check(
          because: '$known, then $value',
          _restartsInput(known, value),
        ).isFalse();
        known = value;
      }
    });
  });

  group('the word the keyboard is composing is drawn underlined', () {
    testWidgets('in the body: the composed characters, and no others', (
      tester,
    ) async {
      await _pump(tester, _Note(body: 'oat milk'));

      await _composes(tester, 'oat milk', const TextRange(start: 4, end: 8));

      check(_bodyDrawnWith(tester, TextDecoration.underline)).equals('milk');
    });
  });

  group('the more sheet says when the note last moved', () {
    testWidgets('a note trashed two days and an hour ago was deleted '
        '2 days ago', (tester) async {
      final note = _Note(
        body: 'milk',
        trashedAt: _secondsBefore(const Duration(days: 2, hours: 1)),
      );
      await _pump(tester, note, now: () => _clock);

      await _openTheMoreSheet(tester);

      expect(find.text('Deleted 2 days ago'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Restore'), findsOneWidget);
    });

    testWidgets('a live note updated three hours ago was edited 3 hours ago, '
        'and says nothing of a deletion', (tester) async {
      final note = _Note(
        body: 'milk',
        updatedAt: _secondsBefore(const Duration(hours: 3, minutes: 5)),
      );
      await _pump(tester, note, now: () => _clock);

      await _openTheMoreSheet(tester);

      expect(find.text('Edited 3 hours ago'), findsOneWidget);
      expect(find.textContaining('Deleted'), findsNothing);
    });

    testWidgets("a trashed note's sheet says when it was deleted and not "
        'when it was edited', (tester) async {
      final note = _Note(
        body: 'milk',
        updatedAt: _secondsBefore(const Duration(hours: 1)),
        trashedAt: _secondsBefore(const Duration(days: 2, hours: 1)),
      );
      await _pump(tester, note, now: () => _clock);

      await _openTheMoreSheet(tester);

      expect(find.text('Deleted 2 days ago'), findsOneWidget);
      expect(find.textContaining('Edited'), findsNothing);
    });

    testWidgets('a note never edited has no heading', (tester) async {
      await _pump(tester, _Note(body: 'milk'), now: () => _clock);

      await _openTheMoreSheet(tester);

      expect(find.textContaining('Edited'), findsNothing);
      expect(find.textContaining('ago'), findsNothing);
      expect(find.text('just now'), findsNothing);
    });

    testWidgets('a note typed into since it opened was edited just now', (
      tester,
    ) async {
      final note = _Note(
        body: 'milk',
        updatedAt: _secondsBefore(const Duration(hours: 3)),
      );
      await _pump(tester, note, now: () => _clock);

      await tester.enterText(find.byType(TextField).last, 'milk and eggs');
      await tester.pumpAndSettle();
      // What the core stamps the edit with; a keystroke re-reads nothing.
      note
        ..body = 'milk and eggs'
        ..updatedAt = _secondsBefore(Duration.zero);
      await _openTheMoreSheet(tester);

      expect(find.text('Edited just now'), findsOneWidget);
    });

    testWidgets('a note trashed on another device while open says when', (
      tester,
    ) async {
      final note = _Note(
        body: 'milk',
        updatedAt: _secondsBefore(const Duration(hours: 1)),
      );
      await _pump(tester, note, now: () => _clock);

      note.trashedAt = _secondsBefore(const Duration(days: 2, hours: 1));
      note.client.raise(_remoteChange);
      await tester.pumpAndSettle();
      await _openTheMoreSheet(tester);

      expect(find.text('Deleted 2 days ago'), findsOneWidget);
      expect(find.textContaining('Edited'), findsNothing);
    });

    testWidgets('a stamp read the core refuses heads the sheet from the '
        'drawn note, and locks nothing', (tester) async {
      final note = _Note(
        body: 'milk',
        updatedAt: _secondsBefore(const Duration(hours: 3, minutes: 5)),
      );
      await _pump(tester, note, now: () => _clock);

      note
        ..updatedAt = _secondsBefore(Duration.zero)
        ..refusesReads = _fault
        ..readRefusalsLeft = 1;
      await _openTheMoreSheet(tester);

      check(note.readRefusalsLeft).equals(0);
      expect(find.text('Edited 3 hours ago'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Delete'), findsOneWidget);
      check(_bodyField(tester).readOnly).isFalse();
    });
  });

  group("the more sheet's Delete asks first", () {
    testWidgets("it asks with the days the core answers, and trashes nothing "
        'while it asks', (tester) async {
      final note = _Note(body: 'milk')..trashWindowDays = 30;
      await _pumpPushed(tester, note);

      await _deleteFromTheMoreSheet(tester);

      expect(find.text('Delete note?'), findsOneWidget);
      expect(find.text(_trashSentence(30)), findsOneWidget);
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
    });

    testWidgets('Delete in the question trashes the note once and leaves', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _deleteFromTheMoreSheet(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsNothing);
    });

    testWidgets('Cancel trashes nothing and keeps the note open', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _deleteFromTheMoreSheet(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.text('Delete note?'), findsNothing);
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      expect(find.text(_trashNotice), findsNothing);
    });

    testWidgets('a tap outside the question trashes nothing and keeps the '
        'note open', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _deleteFromTheMoreSheet(tester);

      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.text('Delete note?'), findsNothing);
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      expect(find.text(_trashNotice), findsNothing);
    });

    testWidgets('a window that cannot be read asks nothing, trashes nothing '
        'and says so', (tester) async {
      final note = _Note(body: 'milk')..refusesTrashWindow = true;
      await _pumpPushed(tester, note);

      await _deleteFromTheMoreSheet(tester);

      expect(find.text('Delete note?'), findsNothing);
      expect(
        find.text('The trash could not be read. Try again.'),
        findsOneWidget,
      );
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      expect(find.text(_trashNotice), findsNothing);
    });

    testWidgets('a note trashed elsewhere while it asks closes the question '
        'as dismissed, says the trash where it can be seen, and stays open '
        'and locked', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _deleteFromTheMoreSheet(tester);
      expect(find.text('Delete note?'), findsOneWidget);

      await _trashElsewhere(tester, note);

      expect(find.text('Delete note?', skipOffstage: false), findsNothing);
      expect(find.text(_movedToTrash).hitTestable(), findsOneWidget);
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      check(_bodyField(tester).readOnly).isTrue();
      expect(find.text(_trashNotice), findsNothing);
    });

    testWidgets("a trashed note's sheet offers Restore and Delete forever, "
        'and neither asks this question', (tester) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      await _pumpPushed(tester, note);
      await _openTheMoreSheet(tester);

      expect(find.widgetWithText(ListTile, 'Restore'), findsOneWidget);
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();

      expect(find.text('Delete forever?'), findsOneWidget);
      expect(find.text('Delete note?'), findsNothing);
    });

    testWidgets("Delete forever asks the trash's question, in its words, "
        'and Cancel deletes nothing', (tester) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      await _pumpPushed(tester, note);
      await _openTheMoreSheet(tester);
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'This note is deleted from every device, with its history. '
          'This cannot be undone.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextButton, 'Delete forever'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_DeleteForever>()).isEmpty();
      expect(find.byType(NoteEditorScreen), findsOneWidget);
    });

    testWidgets('Delete forever refused over a change this device cannot '
        'read closes the editor, and the screen beneath says why', (
      tester,
    ) async {
      final note = _Note(body: 'milk', trashedAt: 1)
        ..refusesDeleteForever = const Failure.noteHasUnreadChange(
          noteId: _noteId,
        );
      await _pumpPushed(tester, note);
      await _openTheMoreSheet(tester);
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(
        note.client.commands.whereType<Command_DeleteForever>(),
      ).length.equals(1);
      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(
        find.text(
          'Not deleted: another device changed this note, and this device '
          'cannot read that change yet.',
        ),
        findsOneWidget,
      );
    });
  });

  group('the screen beneath says the trash, and offers Undo', () {
    testWidgets('Delete in the question closes the editor, and the screen '
        'beneath says the note moved to trash, with Undo', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);

      await _trashFromTheEditor(tester);

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(find.text(_trashNotice), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
    });

    testWidgets('Undo sends one Restore naming the note, after its Trash, '
        'and the notice goes', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _trashFromTheEditor(tester);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      final commands = note.client.commands;
      final restores = commands.whereType<Command_Restore>();
      check(restores.map((restore) => restore.noteId)).deepEquals([_noteId]);
      check(commands.indexOf(restores.single)).isGreaterThan(
        commands.indexOf(commands.whereType<Command_Trash>().single),
      );
      expect(find.text(_trashNotice), findsNothing);
    });

    testWidgets('Undo on a note deleted forever meanwhile says so', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _trashFromTheEditor(tester);

      note.deletedForever();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(find.text('This note was deleted forever.'), findsOneWidget);
      expect(find.text(_trashNotice), findsNothing);
    });

    testWidgets('Undo on a device whose account closed meanwhile says it '
        'is no longer signed in', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _trashFromTheEditor(tester);

      note.closeTheAccount();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Restore>()).length.equals(1);
      expect(find.text(_noLongerSignedIn), findsOneWidget);
      expect(find.textContaining('Try again'), findsNothing);
    });

    testWidgets('Undo refused because the account is not open says the '
        'device is no longer signed in', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _trashFromTheEditor(tester);

      note.refusesRestore = const Failure.accountNotOpen();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(find.text(_noLongerSignedIn), findsOneWidget);
    });

    testWidgets('Undo the core refuses otherwise says the note is still in '
        'the trash, and asks for nothing to be tried again', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _trashFromTheEditor(tester);

      note.refusesRestore = _fault;
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(find.text(_stillInTheTrash), findsOneWidget);
      expect(find.textContaining('Try again'), findsNothing);
    });

    testWidgets('Undo the core does not answer says the core could not be '
        'reached', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _trashFromTheEditor(tester);

      note.stops = (command) => command is Command_Restore;
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(
        find.text('The app could not reach its own core. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('back pressed while the Trash is out closes the editor '
        'once, and the notice still shows over the screen beneath', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      final gate = WithholdingCore(
        note.client,
        withholds: (command) => command is Command_Trash,
      );
      await _pumpPushed(tester, note, core: gate);
      await _trashFromTheEditor(tester);
      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);

      await tester.binding.handlePopRoute();
      await tester.pump();
      gate.release();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(find.text(_trashNotice), findsOneWidget);
    });

    testWidgets('a Delete forever landing as the editor is closed from '
        'outside leaves the screen beneath', (tester) async {
      final note = _Note(body: 'milk', trashedAt: 1);
      final gate = WithholdingCore(
        note.client,
        withholds: (command) => command is Command_DeleteForever,
      );
      final pops = _Pops();
      await _pumpPushed(tester, note, core: gate, pops: pops);
      await _openTheMoreSheet(tester);
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pump();
      final before = pops.count;

      // What the open phase ending does to every route over it.
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .popUntil((route) => route.isFirst);
      await tester.pump();
      gate.release();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      check(pops.count - before).equals(1);
    });

    testWidgets('the more sheet, its read refused as the editor is closed '
        'from outside, is not shown over the screen beneath', (tester) async {
      final note = _Note(body: 'milk');
      final gate = WithholdingCore(note.client);
      await _pumpPushed(tester, note, core: gate);
      note.refusesEveryRead(const Failure.signedOut());
      gate.withholds = (command) => command is Command_Note;
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pump();

      await _closeFromOutsideAndRelease(tester, gate);

      check(tester.takeException()).isNull();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Labels'), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
    });

    testWidgets('the trash question, its window read as the editor is '
        'closed from outside, is not asked over the screen beneath', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      final gate = WithholdingCore(note.client);
      await _pumpPushed(tester, note, core: gate);
      await _openTheMoreSheet(tester);
      gate.withholds = (command) => command is Command_TrashWindow;
      await tester.tap(find.widgetWithText(ListTile, 'Delete'));
      await tester.pump();

      await _closeFromOutsideAndRelease(tester, gate);

      expect(find.text('Delete note?'), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
    });

    testWidgets('the label sheet, its read landing as the editor is closed '
        'from outside, is not opened over the screen beneath', (tester) async {
      final note = _Note(body: 'milk');
      final gate = WithholdingCore(note.client);
      await _pumpPushed(tester, note, core: gate);
      await _openTheMoreSheet(tester);
      gate.withholds = (command) => command is Command_LabelsCarried;
      await tester.tap(find.widgetWithText(ListTile, 'Labels'));
      await tester.pump();

      await _closeFromOutsideAndRelease(tester, gate);

      expect(find.text('Label note'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
    });

    testWidgets('a Trash the core refuses is followed by no notice', (
      tester,
    ) async {
      final note = _Note(body: 'milk')..refusesTrash = _fault;
      await _pumpPushed(tester, note);

      await _trashFromTheEditor(tester);

      check(note.client.commands.whereType<Command_Trash>()).length.equals(1);
      expect(find.text(_trashNotice), findsNothing);
      expect(find.text('Undo'), findsNothing);
    });

    testWidgets('the notice replaces a snackbar already up', (tester) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _deleteFromTheMoreSheet(tester);
      _messenger(tester).showSnackBar(
        const SnackBar(
          content: Text('an earlier word'),
          duration: Duration(minutes: 1),
        ),
      );

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(find.text('an earlier word'), findsNothing);
      expect(find.text(_trashNotice), findsOneWidget);
    });

    testWidgets('the notice goes by itself with nothing pressed', (
      tester,
    ) async {
      final note = _Note(body: 'milk');
      await _pumpPushed(tester, note);
      await _trashFromTheEditor(tester);
      expect(find.text(_trashNotice), findsOneWidget);

      await _outlastTheSnackBar(tester);

      expect(find.text(_trashNotice), findsNothing);
      check(note.client.commands.whereType<Command_Restore>()).isEmpty();
    });
  });

  testWidgets('a control that belongs to a later unit says so', (tester) async {
    await _pump(tester, _Note(body: 'milk'));

    await tester.tap(find.bySemanticsLabel('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Drawing'));
    await tester.pumpAndSettle();

    expect(find.text('This is not built yet.'), findsOneWidget);
  });

  group('a caret the core will not hold leaves the note editable', () {
    testWidgets('a core refusing the caret at the view it hands over reads '
        'once more, says nothing, and the note takes typing', (tester) async {
      // A core defect: every hold refused for the view the read handed
      // over.
      final note = _Note(body: 'milk')..refusesEveryHold(_heldViewRefused);
      await _pump(tester, note);

      await _typeInTheBody(tester, 'milk!');

      check(_reads(note)).equals(2);
      check(_bodyField(tester).readOnly).isFalse();
      check(_bodyField(tester).controller!.text).equals('milk!');
      check(_editsSince(note, 0)).isGreaterThan(0);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text(_cannotBeRead), findsNothing);
      expect(find.text(_couldNotOpen), findsNothing);
      expect(find.text(_coreStopped), findsNothing);
    });
  });

  group('the fake refuses as the core does', () {
    test('a Trash, Restore or DeleteForever naming another note', () async {
      final note = _Note(body: 'milk', trashedAt: 1);
      const other = 'note-2';

      final answers = [
        for (final command in const [
          Command.trash(noteId: other),
          Command.restore(noteId: other),
          Command.deleteForever(noteId: other),
        ])
          await note.client.send(command).reply,
      ];

      check(answers).deepEquals([
        for (var i = 0; i < 3; i++)
          const Reply.refused(failure: Failure.noSuchNote(noteId: other)),
      ]);
    });

    test('a DeleteForever of its note outside the trash', () async {
      final note = _Note(body: 'milk');

      final answer = await note.client
          .send(const Command.deleteForever(noteId: _noteId))
          .reply;

      check(answer).equals(
        const Reply.refused(failure: Failure.noteNotInTrash(noteId: _noteId)),
      );
    });
  });
}

// -------------------------------------------------------------------

const _movedToTrash = 'This note was moved to Trash.';
const _cannotBeEdited = 'Notes in Trash cannot be edited.';
const _couldNotOpen = 'This note could not be opened.';
const _cannotBeRead = 'This note could not be read, so it cannot be edited.';
const _signedOut =
    'This device is no longer signed in, so this note cannot be edited.';

/// The list's words for an account closed under the device.
const _noLongerSignedIn = 'This device is no longer signed in to the account.';
const _stillInTheTrash =
    'That note could not be restored. It is still in the trash.';

/// A tap on a sheet's control after the lock, made only where the
/// sheet is still up to take it: a sheet that stayed would write.
Future<void> _tapIfStillUp(WidgetTester tester, Finder control) async {
  if (control.evaluate().isEmpty) return;
  await tester.tap(control);
  await tester.pumpAndSettle();
}

/// Every label put on or taken off the note, whatever the answer.
List<Command> _labelWrites(_Note note) => [
  for (final command in note.client.commands)
    if (command is Command_AddLabel ||
        command is Command_RemoveLabel ||
        command is Command_ActOnNotes)
      command,
];

/// A refusal no read cures: a record that would not read.
const _fault = Failure.internal(message: 'a record would not read');

const _coreStopped =
    'The app could not reach its own core, so this note cannot be edited.';
const _coreStoppedActLost =
    '$_coreStopped What you typed last could not be kept.';

const _couldNotBeSaved =
    'This note could not be saved, so it cannot be edited.';
const _couldNotBeSavedActLost =
    '$_couldNotBeSaved What you typed last could not be kept.';

/// What every command answers once the actor's thread is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the thread that owned the session is gone',
);

/// Every command: a stopped core answers none, `CloseNote` included.
bool _everyCommand(Command command) => true;

const _notDeleted =
    'The app could not reach its own core, so the note was not deleted.';
const _notRestored =
    'The app could not reach its own core, so the note was not restored.';
const _notMovedToTrash =
    'The app could not reach its own core, so the note was not moved to the '
    'trash.';

/// Another device's edit landing on a note whose read the core now
/// refuses as a fault, for ever as far as the screen can tell.
Future<void> _lockElsewhere(WidgetTester tester, _Note note) async {
  note.refusesEveryRead(_fault);
  note.client.raise(_remoteChange);
  await tester.pumpAndSettle();
}

/// What the core answers a keystroke naming a view it retired.
const _viewRetired = Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1);

/// What a core with a defect answers a hold naming view 0, the view
/// every read of [_Note] hands over: refused, as no correct core
/// refuses the view it holds.
const _heldViewRefused = Failure.viewOutOfDate(
  noteId: _noteId,
  view: 0,
  held: 0,
);

const _couldNotBePlaced =
    'This note changed while you typed. What you typed last could not be '
    'placed.';

const _typingNotPlaced = 'What you typed last could not be placed.';

/// The burst the next keystroke starts, and its resend, are refused for
/// the view the read hands over, which every read of [note] hands over
/// at 0. A core refusing its own answer: a defect, as the real core
/// gives no view out twice (ADR-0043 r4), and the only way to the
/// resend's bound.
void _refusesItsOwnView(_Note note) =>
    note.refusesTheNextEdits(_viewRetired, count: 2);

/// Types " an" into "Buy milk" while a fork reset moves the note under
/// it, so the screen offers " an" to copy.
Future<void> _offersWhatWasTyped(WidgetTester tester, _Note note) async {
  await _focusTheBody(tester, note);
  note
    ..refusesTheNextEdit = _viewRetired
    ..body = 'Call the plumber';
  await tester.enterText(find.byType(TextField).last, 'Buy milk an');
  await tester.pumpAndSettle();
}

/// After [_offersWhatWasTyped], types "!" into the note the field now
/// shows while it moves again, so a second offer, of "!", follows.
Future<void> _offersMoreThatWasTyped(WidgetTester tester, _Note note) async {
  note
    ..refusesTheNextEdit = _viewRetired
    ..body = 'Feed the cat';
  await tester.enterText(find.byType(TextField).last, 'Call the plumber!');
  await tester.pumpAndSettle();
}

/// Puts the keyboard on the body, so the caret move it makes is sent
/// and answered before a test types; answers the edits sent so far.
Future<int> _focusTheBody(WidgetTester tester, _Note note) async {
  await tester.showKeyboard(find.byType(TextField).last);
  await tester.pumpAndSettle();
  return _editsSince(note, 0);
}

/// How many times the note has been read so far.
int _reads(_Note note) => note.client.commands.whereType<Command_Note>().length;

int _editsSince(_Note note, int before) =>
    note.client.commands.whereType<Command_Edit>().length - before;

/// What the platform's clipboard was handed, in order. The channel has
/// no handler in a widget test, so one is installed here. A clipboard
/// that [answersAfter] a while takes the text when it answers.
List<String> _clipboardOf(
  WidgetTester tester, {
  Duration answersAfter = Duration.zero,
}) {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.setData') {
      return null;
    }
    if (answersAfter > Duration.zero) {
      await Future<void>.delayed(answersAfter);
    }
    copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}

const _aSecond = Duration(seconds: 1);

/// As [_clipboardOf], over a clipboard that refuses its first text, as
/// a platform that cannot take it answers.
List<String> _clipboardRefusingOnce(WidgetTester tester) {
  final copied = <String>[];
  var refused = false;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.setData') {
      return null;
    }
    if (!refused) {
      refused = true;
      throw PlatformException(code: 'clipboard', message: 'refused');
    }
    copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}

/// Waits out a snackbar's time on screen and its exit.
Future<void> _outlastTheSnackBar(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 10));
  await tester.pumpAndSettle();
}

const _remoteChange = CoreEvent.noteChanged(
  noteId: _noteId,
  origin: Origin.remote(),
);

Future<void> _pump(
  WidgetTester tester,
  _Note note, {
  DateTime Function()? now,
}) async {
  await CoreHarness(core: note.client).pump(
    tester,
    (core) => NoteEditorScreen(
      core: core,
      noteId: _noteId,
      justCreated: true,
      now: now,
    ),
  );
}

/// The keyboard holding `region` of the body open over `text`, as a
/// soft keyboard leaves the last word once the person stops typing.
Future<void> _composes(
  WidgetTester tester,
  String text,
  TextRange region,
) async {
  await tester.showKeyboard(find.byType(TextField).last);
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: region.end),
      composing: region,
    ),
  );
  await tester.pump();
}

/// The body's characters drawn carrying `decoration`, in order: what
/// its field paints, each piece's style resolved against those above.
String _bodyDrawnWith(WidgetTester tester, TextDecoration decoration) {
  final field = tester.state<EditableTextState>(
    find.descendant(
      of: find.byType(TextField).last,
      matching: find.byType(EditableText),
    ),
  );
  final drawn = StringBuffer();
  void visit(InlineSpan span, TextStyle above) {
    final style = above.merge(span.style);
    if (span is! TextSpan) {
      return;
    }
    if (style.decoration?.contains(decoration) ?? false) {
      drawn.write(span.text ?? '');
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, style);
    }
  }

  visit(field.buildTextSpan(), const TextStyle());
  return drawn.toString();
}

/// Every value the framework wrote to the platform, in order.
List<TextEditingValue> _written(WidgetTester tester) => [
  for (final call in tester.testTextInput.log)
    if (call.method == 'TextInput.setEditingState')
      TextEditingValue.fromJSON(call.arguments as Map<String, dynamic>),
];

/// The pinned engine's rule for a value the framework writes
/// (`TextInputPlugin.setTextInputEditingState` and `composingChanged`,
/// SDK 3.41.9), restated: the input method restarts when the value it
/// last knew held a region, and the written one's region differs from
/// it in length or in any character.
bool _restartsInput(TextEditingValue known, TextEditingValue written) {
  final open = known.composing;
  final length = open.end - open.start;
  if (open.start < 0 || length <= 0) {
    return false;
  }
  final next = written.composing;
  if (next.end - next.start != length) {
    return true;
  }
  for (var unit = 0; unit < length; unit++) {
    if (known.text.codeUnitAt(open.start + unit) !=
        written.text.codeUnitAt(next.start + unit)) {
      return true;
    }
  }
  return false;
}

/// Another device's edit landing, and the frames that follow it, with
/// no keystroke in between.
Future<void> _raiseRemote(WidgetTester tester, _Note note) async {
  note.client.raise(
    const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
  );
  for (var frame = 0; frame < 5; frame++) {
    await tester.pump();
  }
}

/// What a pass that pulled another device's trash raises.
Future<void> _trashElsewhere(WidgetTester tester, _Note note) async {
  note.trashedAt = 1;
  note.client.raise(_remoteChange);
  await tester.pumpAndSettle();
}

ScaffoldMessengerState _messenger(WidgetTester tester) =>
    tester.state(find.byType(ScaffoldMessenger));

/// The editor on a route of its own, so backing out has somewhere to go
/// and the snackbar has somewhere to land.
Future<void> _pumpPushed(
  WidgetTester tester,
  _Note note, {
  CoreClient? core,
  _Pops? pops,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: [?pops],
      home: _Host(core: core ?? note.client, noteId: _noteId),
    ),
  );
  await tester.tap(find.text('write a note'));
  await tester.pumpAndSettle();
  addTearDown(note.client.close);
}

/// Pops every route over the first, as the open phase ending does, and
/// lets [gate]'s held answers land one frame later, while the editor is
/// still animating out and so still mounted.
Future<void> _closeFromOutsideAndRelease(
  WidgetTester tester,
  WithholdingCore gate,
) async {
  tester
      .state<NavigatorState>(find.byType(Navigator))
      .popUntil((route) => route.isFirst);
  await tester.pump();
  gate.release();
  await tester.pumpAndSettle();
}

/// Counts the routes popped, so a test sees a second pop that would
/// take the screen beneath along with the editor.
final class _Pops extends NavigatorObserver {
  var count = 0;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    count += 1;
  }
}

/// Back pressed twice with no frame between: the second press lands
/// while the first leave still waits on the core.
Future<void> _pressBackTwice(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.binding.handlePopRoute();
  await tester.pump();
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

/// The clock the more sheet's tests run on, far from the real now, so a
/// sheet that read the platform's clock says something else.
final _clock = DateTime.utc(2031, 5, 17, 12);

/// The Unix seconds [elapsed] before [_clock], as the core stamps them.
int _secondsBefore(Duration elapsed) =>
    _clock.subtract(elapsed).millisecondsSinceEpoch ~/ 1000;

Future<void> _openTheMoreSheet(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('More'));
  await tester.pumpAndSettle();
}

Future<void> _deleteFromTheMoreSheet(WidgetTester tester) async {
  await _openTheMoreSheet(tester);
  await tester.tap(find.widgetWithText(ListTile, 'Delete'));
  await tester.pumpAndSettle();
}

/// The more sheet's Delete, and Delete in the question it asks.
Future<void> _trashFromTheEditor(WidgetTester tester) async {
  await _deleteFromTheMoreSheet(tester);
  await tester.tap(find.widgetWithText(TextButton, 'Delete'));
  await tester.pumpAndSettle();
}

/// What the screen beneath says once the editor has trashed the note.
const _trashNotice = 'Note moved to trash';

/// The list's sentence for one note, word for word.
String _trashSentence(int days) =>
    'This note will be moved to the trash and permanently deleted from '
    'all your devices after $days days.';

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
    this.trashedAt,
    this.updatedAt,
  }) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  /// What the note reads as; a test changes it before another device's
  /// edit is raised.
  String body;

  /// Where a held caret resolves to, in scalars, or null to refuse it.
  int? resolvesTo;

  /// The trash stamp the next read answers; a restore clears it. While
  /// it is set a `SetColour` is refused `NoteInTrash`, as the core
  /// refuses it.
  int? trashedAt;

  /// The last edit's Unix seconds the next read answers.
  int? updatedAt;

  /// How many of the next reads answer with a reply of the wrong kind,
  /// which is trouble and not a refusal.
  var failsReads = 0;

  /// What the next reads are refused with, and how many of them: a
  /// bound, so a screen that kept asking fails on a count and the test
  /// ends. Past it the note reads.
  Failure? refusesReads;
  var readRefusalsLeft = 0;

  /// What the next edit is refused with, once, or as many times as
  /// [refusesTheNextEdits] says.
  Failure? refusesTheNextEdit;
  var _editRefusalsAfterTheNext = 0;

  /// Refuses the next [count] edits with [failure].
  void refusesTheNextEdits(Failure failure, {required int count}) {
    refusesTheNextEdit = failure;
    _editRefusalsAfterTheNext = count - 1;
  }

  void refusesEveryRead(Failure failure) {
    refusesReads = failure;
    readRefusalsLeft = 20;
  }

  /// What the next caret holds are refused with, and how many of them,
  /// bounded as the reads are. Set to refuse the view every read hands
  /// over, it stands for a core defect: no correct core refuses the
  /// view it holds.
  Failure? refusesHolds;
  var holdRefusalsLeft = 0;

  void refusesEveryHold(Failure failure) {
    refusesHolds = failure;
    holdRefusalsLeft = 20;
  }

  /// Whether the account is closed: every command but a read and the
  /// way out's is refused `NoAccount`, as the core refuses them.
  var _accountClosed = false;

  /// The account closed under the note, from now on: its reads are
  /// refused as [refusesEveryRead] says, and every other command but
  /// `CloseNote` as [_accountClosed] does.
  void closeTheAccount() {
    _accountClosed = true;
    refusesEveryRead(const Failure.noAccount());
  }

  final String title;
  final bool canUndo;

  /// The names the note carries, as the next `Note` read answers them;
  /// every `AddLabel` and `RemoveLabel` changes them.
  List<String> labels;

  List<Label> labelsOnFile = const [
    Label(id: 'l-work', name: 'Work', trashed: false, aliases: []),
    Label(id: 'l-home', name: 'Home', trashed: false, aliases: []),
  ];
  var refusesLabelsCarried = false;
  var refusesAddLabel = false;

  /// The days `TrashWindow` answers; not 7, so a question that said a
  /// fixed week reads differently.
  var trashWindowDays = 14;
  var refusesTrashWindow = false;

  /// What `Trash` and `Restore` are refused with, from when it is set.
  Failure? refusesTrash;
  Failure? refusesRestore;

  /// What `DeleteForever` is refused with, from when it is set.
  Failure? refusesDeleteForever;

  /// The note deleted for good meanwhile, on another device: `Trash`
  /// and `Restore` are refused as the core refuses a note it no longer
  /// holds.
  void deletedForever() {
    refusesTrash = const Failure.noSuchNote(noteId: _noteId);
    refusesRestore = const Failure.noSuchNote(noteId: _noteId);
  }

  /// Which commands meet a core whose actor has stopped, from when it
  /// is set: each throws `CoreUnavailable(stopped)` where its reply
  /// would be, as the bridge's typed calls meet it. Null answers all.
  bool Function(Command command)? stops;

  Reply _answer(Command command) {
    if (stops case final which? when which(command)) {
      throw _stopped;
    }
    if (_accountClosed &&
        command is! Command_Note &&
        command is! Command_CloseNote) {
      return const Reply.refused(failure: Failure.noAccount());
    }
    return _answering(command);
  }

  /// Whether a session holds the note. The core answers no read of a
  /// note no session holds, and neither does this.
  var _held = false;

  Reply _holding(bool held) {
    _held = held;
    return const Reply.done();
  }

  Reply _answering(Command command) => switch (command) {
    Command_TrashWindow() =>
      refusesTrashWindow
          ? const Reply.refused(failure: Failure.internal(message: 'no'))
          : Reply.trashWindow(days: trashWindowDays),
    Command_OpenNote() => _holding(true),
    Command_CloseNote() => _holding(false),
    Command_Note() when !_held => const Reply.refused(
      failure: Failure.noteNotOpen(noteId: _noteId),
    ),
    Command_Note() => _read(),
    Command_Trash(:final noteId) ||
    Command_Restore(:final noteId) ||
    Command_DeleteForever(:final noteId) when noteId != _noteId =>
      Reply.refused(failure: Failure.noSuchNote(noteId: noteId)),
    Command_Trash() => switch (refusesTrash) {
      final refusal? => Reply.refused(failure: refusal),
      null => const Reply.done(),
    },
    Command_Restore() => switch (refusesRestore) {
      final refusal? => Reply.refused(failure: refusal),
      null => _restored(),
    },
    Command_DeleteForever() => switch (refusesDeleteForever) {
      final refusal? => Reply.refused(failure: refusal),
      null when trashedAt == null => const Reply.refused(
        failure: Failure.noteNotInTrash(noteId: _noteId),
      ),
      null => const Reply.done(),
    },
    Command_Edit() => _edited(),
    Command_SetColour() when trashedAt != null => const Reply.refused(
      failure: Failure.noteInTrash(noteId: _noteId),
    ),
    Command_HoldCaret() => _caretHeld(),
    Command_ResolveCaret() => _resolved(),
    Command_LabelsMatching(:final query) => Reply.labels(
      labels: _matching(query),
    ),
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
    Command_ActOnNotes(:final noteIds, :final action) => _labelBatch(
      noteIds,
      action,
    ),
    _ => const Reply.done(),
  };

  /// The label sheet's batch over this one note, answered as the core
  /// answers it: applied, or refused with what a single `AddLabel` gets.
  Reply _labelBatch(List<String> noteIds, NoteAction action) {
    final (labelId, on) = switch (action) {
      NoteAction_AddLabel(:final labelId) => (labelId, true),
      NoteAction_RemoveLabel(:final labelId) => (labelId, false),
      _ => throw StateError('the sheet sends label actions only'),
    };
    if (on && refusesAddLabel) {
      return Reply.actedOnNotes(
        applied: const [],
        refused: [
          for (final noteId in noteIds)
            NoteRefusal(
              noteId: noteId,
              failure: Failure.noSuchNote(noteId: noteId),
            ),
        ],
      );
    }
    _label(labelId, on: on);
    return Reply.actedOnNotes(applied: noteIds, refused: const []);
  }

  Reply _edited() {
    if (refusesTheNextEdit case final refusal?) {
      if (_editRefusalsAfterTheNext > 0) {
        _editRefusalsAfterTheNext -= 1;
      } else {
        refusesTheNextEdit = null;
      }
      return Reply.refused(failure: refusal);
    }
    return Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    );
  }

  Reply _read() {
    if (failsReads > 0) {
      failsReads -= 1;
      return const Reply.done();
    }
    if (refusesReads case final refusal? when readRefusalsLeft > 0) {
      readRefusalsLeft -= 1;
      return Reply.refused(failure: refusal);
    }
    return Reply.noteRead(
      note: noteSaying(
        body,
        title: title,
        labels: labels,
        canUndo: canUndo,
        trashedAt: trashedAt,
        updatedAt: updatedAt,
      ),
    );
  }

  Reply _caretHeld() {
    if (refusesHolds case final refusal? when holdRefusalsLeft > 0) {
      holdRefusalsLeft -= 1;
      return Reply.refused(failure: refusal);
    }
    return const Reply.caretHeld(anchorId: 1);
  }

  Reply _restored() {
    trashedAt = null;
    return const Reply.done();
  }

  Reply _made(String name) {
    labelsOnFile = [
      ...labelsOnFile,
      Label(id: 'made', name: name, trashed: false, aliases: []),
    ];
    return const Reply.labelCreated(labelId: 'made');
  }

  /// The active labels on file whose name contains [query], case
  /// ignored: the core's fold on names with no accent in them.
  List<Label> _matching(String query) => [
    for (final label in labelsOnFile)
      if (!label.trashed &&
          label.name.toLowerCase().contains(query.toLowerCase()))
        label,
  ];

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

  Reply _resolved() {
    final at = resolvesTo;
    return at == null
        ? const Reply.refused(failure: Failure.noSuchAnchor(anchorId: 1))
        : Reply.caretAt(at: at);
  }
}
