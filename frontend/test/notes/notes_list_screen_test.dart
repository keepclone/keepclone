import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

import '../support/test_harness.dart';

void main() {
  testWithHarness('shows an empty state with no notes', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.text('No notes yet').evaluate()).isNotEmpty();
  });

  testWithHarness('a created note appears in the list reactively', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await harness.noteService.createNote();
    await tester.pumpAndSettle();

    check(find.text('Untitled note').evaluate()).isNotEmpty();
    check(find.text('No notes yet').evaluate()).isEmpty();
  });

  testWithHarness("a card shows its note's stored preview", (
    tester,
    harness,
  ) async {
    // The card builds it from the item it was handed, so the text is there
    // on the first frame rather than a frame later: no `pumpAndSettle` is
    // doing the work here.
    final note = await harness.noteService.createNote();
    final document = Document.blank()
      ..insert([0], [paragraphNode(text: 'milk, bread and coffee')]);
    await harness.noteService.recordTransaction(
      noteId: note.id,
      documentJson: document.toJson(),
    );

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    final preview = find.descendant(
      of: find.byType(NoteCard),
      matching: find.text('milk, bread and coffee'),
    );
    check(preview.evaluate()).isNotEmpty();
  });

  group('backing out of a note made from the button', () {
    /// The whole path a user takes: the list, the button, the editor, back.
    Future<void> openANewNote(WidgetTester tester, TestHarness harness) async {
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
    }

    Future<void> goBack(WidgetTester tester) async {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    testWithHarness('with nothing written in it discards it, and says so', (
      tester,
      harness,
    ) async {
      await openANewNote(tester, harness);

      await goBack(tester);

      check(find.text('Empty note discarded').evaluate()).isNotEmpty();
      // Out of the list because it is in the trash, which is where Keep
      // puts a discarded note rather than deleting it outright.
      check(find.text('No notes yet').evaluate()).isNotEmpty();
    });

    testWithHarness('with a title in it keeps it, and says nothing', (
      tester,
      harness,
    ) async {
      await openANewNote(tester, harness);
      await tester.enterText(
        find.widgetWithText(TextField, 'Title'),
        'Groceries',
      );
      await tester.pumpAndSettle();

      await goBack(tester);

      check(find.text('Empty note discarded').evaluate()).isEmpty();
      check(find.text('Groceries').evaluate()).isNotEmpty();
    });
  });

  testWithHarness('the sync icon carries the pending count, not the account', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.cloud_done_outlined).evaluate()).isNotEmpty();
    check(
      find
          .descendant(
            of: find.byIcon(Icons.account_circle_outlined),
            matching: find.byType(Badge),
          )
          .evaluate(),
    ).isEmpty();

    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(
      find
          .descendant(of: find.byType(Badge), matching: find.text('1'))
          .evaluate(),
    ).isNotEmpty();
    check(find.byIcon(Icons.cloud_upload_outlined).evaluate()).isNotEmpty();
  });

  testWithHarness('tapping the sync icon opens the account screen', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.cloud_done_outlined));
    await tester.pumpAndSettle();

    check(find.byType(AccountScreen).evaluate()).isNotEmpty();
  });

  testWithHarness('a note whose record is held is marked, and says why', (
    tester,
    harness,
  ) async {
    // The screen behind the sync icon names records; this is what answers
    // "which note is that?" (`doc/adr/0024-unapplicable-records-are-quarantined.md`
    // §9 keeps titles off that screen).
    final note = await harness.noteService.createNote();
    await harness.quarantine.hold(
      seq: 4,
      recordId: note.id,
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: undecryptableEnvelope,
      failedInAppVersion: '1.0.0',
    );
    await harness.syncModule.refreshStatus();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    final marker = find.descendant(
      of: find.byType(NoteCard),
      matching: find.byIcon(Icons.sync_problem),
    );
    check(marker.evaluate()).isNotEmpty();
    // The reason is on the marker rather than only in its colour.
    final icon = tester.widget<Icon>(marker);
    check(icon.semanticLabel).isNotNull().contains('does not have the key');
  });

  testWithHarness('a note held only by its own editor carries no marker', (
    tester,
    harness,
  ) async {
    // Nothing has gone wrong with it — the hold is the editor's own — so
    // marking it would report the user's typing as a fault
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
    final note = await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    final rows = await harness.syncRepository.outboxRows();
    final mine = rows.where((row) => row.recordId == note.id);
    await harness.syncRepository.holdRows(
      mine.map((row) => row.localId),
      OutboxHold.frozenByOwningDomain,
    );
    await harness.syncModule.refreshStatus();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(
      find
          .descendant(
            of: find.byType(NoteCard),
            matching: find.byIcon(Icons.sync_problem),
          )
          .evaluate(),
    ).isEmpty();
  });

  testWithHarness('a note with nothing outstanding carries none either', (
    tester,
    harness,
  ) async {
    await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.sync_problem).evaluate()).isEmpty();
  });

  testWithHarness('pinning a note puts no pin icon on its card', (
    tester,
    harness,
  ) async {
    // A card says nothing about pinned state, in either direction: the
    // control is the editor's, and what the list owes the user is a section
    // for pinned notes rather than a marker on each one (`F052`). Until
    // that lands, pinning shows only in the order the list is in.
    final note = await harness.noteService.createNote();
    await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await harness.noteService.togglePinned(note.id);
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.push_pin).evaluate()).isEmpty();
    check(find.byIcon(Icons.push_pin_outlined).evaluate()).isEmpty();
  });
}
