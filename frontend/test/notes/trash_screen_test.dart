import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/note_palette.dart';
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

  testWithHarness('the drawer opens the trash', (tester, harness) async {
    await trashedNote(harness, 'Shopping list');

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trash'));
    await tester.pumpAndSettle();

    check(find.byType(TrashScreen).evaluate()).isNotEmpty();
    check(find.text('Shopping list').evaluate()).isNotEmpty();
  });

  testWithHarness('a trashed note keeps its colour', (tester, harness) async {
    // The trash is where a note is recognised rather than read, and its
    // colour is a large part of how one is recognised.
    final coral = NotePalette.swatches.first;
    final noteId = await trashedNote(harness, 'Shopping list');
    await harness.noteService.setColour(noteId, coral.value);

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();

    final material = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(TrashedNoteCard),
            matching: find.byType(Material),
          )
          .first,
    );
    check(material.color).isNotNull();
    check(
      ElevationOverlay.applySurfaceTint(
        material.color ?? coral.light,
        material.surfaceTintColor,
        material.elevation,
      ),
    ).equals(coral.light);
  });

  testWithHarness('an empty trash says so', (tester, harness) async {
    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();

    check(find.text('Nothing in Trash').evaluate()).isNotEmpty();
    check(find.byType(TrashedNoteCard).evaluate()).isEmpty();
  });

  testWithHarness('a trashed card shows its stored preview', (
    tester,
    harness,
  ) async {
    // The text arrives with the item the card is handed. Nothing here waits
    // for a read the card started itself, which is what it used to do on
    // every build.
    final note = await harness.noteService.createNote();
    final document = Document.blank()
      ..insert([0], [paragraphNode(text: 'milk, bread and coffee')]);
    await harness.noteService.recordTransaction(
      noteId: note.id,
      documentJson: document.toJson(),
    );
    await harness.noteService.trash(note.id);

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();

    final preview = find.descendant(
      of: find.byType(TrashedNoteCard),
      matching: find.text('milk, bread and coffee'),
    );
    check(preview.evaluate()).isNotEmpty();
  });

  testWithHarness('a note trashed while it is open appears in the list', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();
    check(find.byType(TrashedNoteCard).evaluate()).isEmpty();

    await trashedNote(harness, 'Shopping list');
    await tester.pumpAndSettle();

    check(find.byType(TrashedNoteCard).evaluate()).length.equals(1);
  });

  group('the banner', () {
    testWithHarness('reads the account\'s window rather than seven days', (
      tester,
      harness,
    ) async {
      await harness.settingsService.setTrashWindow(const Duration(days: 30));

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();

      check(
        find.text('Notes in Trash are deleted after 30 days.').evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('follows a window changed while it is on screen', (
      tester,
      harness,
    ) async {
      // The window is the account's, so another device can change it under an
      // open trash screen.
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
    });

    testWithHarness('stays dismissed, and only on this device', (
      tester,
      harness,
    ) async {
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
      // owed to it (`settings/domain/device_preferences_service.dart`).
      check(
        await harness.database.select(harness.database.recordSnapshots).get(),
      ).isEmpty();
      check(
        await harness.database
            .select(harness.database.scheduledSnapshots)
            .get(),
      ).isEmpty();
    });
  });

  testWithHarness('restoring a note puts it back in the notes list', (
    tester,
    harness,
  ) async {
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
  });

  group('delete forever', () {
    testWithHarness('asks first, and cancelling keeps the note', (
      tester,
      harness,
    ) async {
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
    });

    testWithHarness('confirmed, it purges the note ahead of its window', (
      tester,
      harness,
    ) async {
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
    });
  });

  group('empty trash', () {
    testWithHarness('is offered behind one confirmation', (
      tester,
      harness,
    ) async {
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
    });

    testWithHarness('names how many notes it is about to destroy', (
      tester,
      harness,
    ) async {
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
    });

    testWithHarness('is disabled with nothing in the trash', (
      tester,
      harness,
    ) async {
      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty trash'));
      await tester.pumpAndSettle();

      // The menu is still open and nothing was asked: a disabled entry
      // reports the shape of the screen without acting on it.
      check(find.textContaining('will be deleted').evaluate()).isEmpty();
    });
  });

  testWithHarness('tapping a card opens the note read-only', (
    tester,
    harness,
  ) async {
    await trashedNote(harness, 'Shopping list');

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TrashedNoteCard));
    await tester.pumpAndSettle();

    check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
    final title = tester.widget<TextField>(find.byType(TextField).first);
    check(title.readOnly).isTrue();
  });
}
