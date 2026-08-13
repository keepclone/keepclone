import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/trash/trash_screen.dart';
import 'package:keepclone/notes/presentation/trash/widgets/trash_banner.dart';
import 'package:keepclone/notes/presentation/trash/widgets/trashed_note_card.dart';

import '../support/test_harness.dart';

void main() {
  /// A note in the trash, titled so the card can be found by its text.
  Future<String> trashedNote(TestHarness harness, String title) async {
    final note = await harness.noteService.createNote();
    await harness.noteService.updateTitle(note.id, title);
    await harness.noteService.trash(note.id);
    return note.id;
  }

  testWidgets('the drawer opens the trash', (tester) async {
    final harness = TestHarness();
    await trashedNote(harness, 'Shopping list');

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trash'));
    await tester.pumpAndSettle();

    check(find.byType(TrashScreen).evaluate()).isNotEmpty();
    check(find.text('Shopping list').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('an empty trash says so', (tester) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();

    check(find.text('Nothing in Trash').evaluate()).isNotEmpty();
    check(find.byType(TrashedNoteCard).evaluate()).isEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('a note trashed while it is open appears in the list', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();
    check(find.byType(TrashedNoteCard).evaluate()).isEmpty();

    await trashedNote(harness, 'Shopping list');
    await tester.pumpAndSettle();

    check(find.byType(TrashedNoteCard).evaluate()).length.equals(1);

    await tearDownHarness(tester, harness);
  });

  group('the banner', () {
    testWidgets('reads the account\'s window rather than seven days', (
      tester,
    ) async {
      final harness = TestHarness();
      await harness.settingsService.setTrashWindow(const Duration(days: 30));

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();

      check(
        find.text('Notes in Trash are deleted after 30 days.').evaluate(),
      ).isNotEmpty();

      await tearDownHarness(tester, harness);
    });

    testWidgets('follows a window changed while it is on screen', (
      tester,
    ) async {
      // The window is the account's, so another device can change it under an
      // open trash screen.
      final harness = TestHarness();

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      check(
        find.text('Notes in Trash are deleted after 7 days.').evaluate(),
      ).isNotEmpty();

      await harness.settingsService.setTrashWindow(const Duration(days: 14));
      await tester.pumpAndSettle();

      check(
        find.text('Notes in Trash are deleted after 14 days.').evaluate(),
      ).isNotEmpty();

      await tearDownHarness(tester, harness);
    });

    testWidgets('stays dismissed, and only on this device', (tester) async {
      final harness = TestHarness();

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Got it'));
      await tester.pumpAndSettle();

      check(find.byType(TrashBanner).evaluate()).isEmpty();

      // Durable: a second visit does not ask again.
      await tester.pumpWidget(harness.wrap(const SizedBox()));
      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      check(find.byType(TrashBanner).evaluate()).isEmpty();

      // And device-local: nothing about the account changed, so nothing is
      // owed to it (`settings/data/device_preferences.dart`).
      check(
        await harness.database.select(harness.database.recordSnapshots).get(),
      ).isEmpty();
      check(
        await harness.database
            .select(harness.database.scheduledSnapshots)
            .get(),
      ).isEmpty();

      await tearDownHarness(tester, harness);
    });
  });

  testWidgets('restoring a note puts it back in the notes list', (
    tester,
  ) async {
    final harness = TestHarness();
    final noteId = await trashedNote(harness, 'Shopping list');

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Restore'));
    await tester.pumpAndSettle();

    check(find.byType(TrashedNoteCard).evaluate()).isEmpty();
    // Read as a future rather than off `watchNotes`: a watched query cannot
    // be awaited from a widget test body at all
    // (`test/support/test_harness.dart`). A cleared stamp is the whole of
    // being restored, and it is what the notes list queries on
    // (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
    check(
      await harness.noteService.getNote(noteId),
    ).isNotNull().has((note) => note.trashedAt, 'trashedAt').isNull();

    await tearDownHarness(tester, harness);
  });

  group('delete forever', () {
    testWidgets('asks first, and cancelling keeps the note', (tester) async {
      final harness = TestHarness();
      final noteId = await trashedNote(harness, 'Shopping list');

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(find.byType(TrashedNoteCard).evaluate()).length.equals(1);
      check(await harness.noteService.trashedPastWindow()).isEmpty();
      check(await harness.noteService.getNote(noteId)).isNotNull();

      await tearDownHarness(tester, harness);
    });

    testWidgets('confirmed, it purges the note ahead of its window', (
      tester,
    ) async {
      final harness = TestHarness();
      final noteId = await trashedNote(harness, 'Shopping list');

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete forever').last);
      await tester.pumpAndSettle();

      check(find.byType(TrashedNoteCard).evaluate()).isEmpty();
      // What sync will ask the server to drop on the next flush, which is
      // where the `DELETE` comes from (`SyncEngine._purgeFinishedRecords`).
      check(await harness.noteService.trashedPastWindow()).deepEquals([noteId]);

      await tearDownHarness(tester, harness);
    });
  });

  group('empty trash', () {
    testWidgets('is offered behind one confirmation', (tester) async {
      final harness = TestHarness();
      final first = await trashedNote(harness, 'Shopping list');
      final second = await trashedNote(harness, 'Reading list');

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty trash').last);
      await tester.pumpAndSettle();

      check(find.text('Nothing in Trash').evaluate()).isNotEmpty();
      check(
        await harness.noteService.trashedPastWindow(),
      ).unorderedEquals([first, second]);

      await tearDownHarness(tester, harness);
    });

    testWidgets('names how many notes it is about to destroy', (tester) async {
      final harness = TestHarness();
      await trashedNote(harness, 'Shopping list');
      await trashedNote(harness, 'Reading list');

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty trash'));
      await tester.pumpAndSettle();

      check(
        find.textContaining('2 notes will be deleted').evaluate(),
      ).isNotEmpty();

      await tearDownHarness(tester, harness);
    });

    testWidgets('is disabled with nothing in the trash', (tester) async {
      final harness = TestHarness();

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty trash'));
      await tester.pumpAndSettle();

      // The menu is still open and nothing was asked: a disabled entry
      // reports the shape of the screen without acting on it.
      check(find.textContaining('will be deleted').evaluate()).isEmpty();

      await tearDownHarness(tester, harness);
    });
  });

  testWidgets('tapping a card opens the note read-only', (tester) async {
    final harness = TestHarness();
    await trashedNote(harness, 'Shopping list');

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TrashedNoteCard));
    await tester.pumpAndSettle();

    check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
    final title = tester.widget<TextField>(find.byType(TextField).first);
    check(title.readOnly).isTrue();

    await tearDownHarness(tester, harness);
  });
}
