import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/note_palette.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/trash/trash_screen.dart';
import 'package:keepclone/notes/presentation/trash/widgets/trash_confirmations.dart';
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

  /// A stale-based edit, as the outbox gate hands one over.
  NoteSnapshot forkedEdit(String title) {
    final now = DateTime.now();
    return NoteSnapshot(
      rank: 'n',
      title: title,
      pinned: false,
      archived: false,
      labelIds: const [],
      createdAt: now,
      updatedAt: now,
      document: null,
    );
  }

  /// The copy "keep both" mints off [noteId], found by the row that was not
  /// there before.
  ///
  /// Read out of the table rather than off a stream: a widget test that
  /// awaits a drift stream deadlocks against the fake clock
  /// (`frontend/doc/architecture/testing.md`).
  Future<String> copyOf(
    TestHarness harness,
    String noteId,
    String title,
  ) async {
    final before = await harness.database.select(harness.database.notes).get();
    await harness.noteService.keepBoth(
      noteId,
      forkedEdit(title),
      basedOn: 'change-1',
    );
    final after = await harness.database.select(harness.database.notes).get();
    final known = {for (final row in before) row.id};
    return after.firstWhere((row) => !known.contains(row.id)).id;
  }

  /// A note in the trash whose past a live copy of it still depends on.
  Future<({String originalId, String copyId})> trashedWithACopy(
    TestHarness harness, {
    String title = 'Shopping list',
  }) async {
    final original = await harness.noteService.createNote();
    await harness.noteService.updateTitle(original.id, title);
    final copyId = await copyOf(harness, original.id, '$title, my version');
    await harness.noteService.trash(original.id);
    return (originalId: original.id, copyId: copyId);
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

  testWithHarness('a trashed checklist shows its unticked items with boxes', (
    tester,
    harness,
  ) async {
    // The same read model as the notes list, so the trash renders Keep's
    // checklist card too -- and its own smaller bound
    // (`TrashedNoteCard.previewBounds`).
    final note = await harness.noteService.createNote();
    await harness.noteService.recordTransaction(
      noteId: note.id,
      documentJson: _checklistDocument(),
    );
    await harness.noteService.trash(note.id);

    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();

    check(
      find
          .descendant(
            of: find.byType(TrashedNoteCard),
            matching: find.byIcon(Icons.check_box_outline_blank),
          )
          .evaluate(),
    ).length.equals(2);
    check(find.text('bread').evaluate()).isEmpty();
    // No room for either extra row on a 220-pixel tile, so neither is drawn.
    check(find.textContaining('checked item').evaluate()).isEmpty();
  });

  testWithHarness('a trashed card holds its tile at a raised font scale', (
    tester,
    harness,
  ) async {
    // The tile is a fixed 220 pixels, so a preview that wants more than is
    // left of it has to be cut rather than overflow the column it is in.
    final note = await harness.noteService.createNote();
    final document = Document.blank()
      ..insert(
        [0],
        [
          for (var index = 0; index < 6; index++)
            paragraphNode(text: 'a line of a note that is long enough to wrap'),
        ],
      );
    await harness.noteService.recordTransaction(
      noteId: note.id,
      documentJson: document.toJson(),
    );
    await harness.noteService.trash(note.id);

    await tester.pumpWidget(
      harness.wrap(
        const MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(2)),
          child: TrashScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    check(find.byType(TrashedNoteCard).evaluate()).isNotEmpty();
    check(tester.takeException()).isNull();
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

  group('the history a delete would take with it', () {
    testWithHarness('delete forever says how many notes lose their past', (
      tester,
      harness,
    ) async {
      await trashedWithACopy(harness);

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete forever'));
      await tester.pumpAndSettle();

      // The sentence the note already had, and the cost after it.
      check(
        find
            .textContaining('This note is deleted from every device')
            .evaluate(),
      ).isNotEmpty();
      check(
        find
            .textContaining(
              'This note holds the earlier versions of 1 other note that was '
              'split off it.',
            )
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('a note nothing forked off asks what it always asked', (
      tester,
      harness,
    ) async {
      await trashedNote(harness, 'Shopping list');

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete forever'));
      await tester.pumpAndSettle();

      check(
        find
            .text(
              'This note is deleted from every device, with its history. This '
              'cannot be undone.',
            )
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('cancelling a warned delete writes nothing', (
      tester,
      harness,
    ) async {
      final notes = await trashedWithACopy(harness);

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(await harness.noteService.trashedPastWindow()).isEmpty();
      check(await harness.noteService.getNote(notes.originalId)).isNotNull();
      check(await harness.noteService.getNote(notes.copyId)).isNotNull();
    });

    testWithHarness('empty trash counts the notes losing out, not the cards', (
      tester,
      harness,
    ) async {
      // O and its copy A are both in the trash, and A's own copy B is live.
      // B loses the same past twice over, and the question is about B.
      final original = await harness.noteService.createNote();
      final middle = await copyOf(harness, original.id, 'my version');
      await copyOf(harness, middle, 'my other version');
      await harness.noteService.trash(original.id);
      await harness.noteService.trash(middle);

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty trash'));
      await tester.pumpAndSettle();

      check(
        find
            .textContaining(
              'These notes hold the earlier versions of 1 other note that '
              'was split off them.',
            )
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('a card says what still depends on the note', (
      tester,
      harness,
    ) async {
      // The retention window running out asks nobody, so the card is where
      // the dependency has to be said while there is still time to act.
      await trashedWithACopy(harness);

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();

      check(
        find.text("1 note shares this note's history").evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('a card nothing forked off says nothing', (
      tester,
      harness,
    ) async {
      await trashedNote(harness, 'Shopping list');

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();

      check(find.textContaining('shares this note').evaluate()).isEmpty();
    });

    testWithHarness('the line goes when the last dependent is trashed', (
      tester,
      harness,
    ) async {
      final notes = await trashedWithACopy(harness);

      await tester.pumpWidget(harness.wrap(const TrashScreen()));
      await tester.pumpAndSettle();
      check(
        find.text("1 note shares this note's history").evaluate(),
      ).isNotEmpty();

      // Trashed from somewhere else entirely; nothing tells this screen.
      await harness.noteService.trash(notes.copyId);
      await tester.pumpAndSettle();

      check(find.textContaining('shares this note').evaluate()).isEmpty();
    });
  });

  /// No harness: the question is the shared builder's own, and mounting it
  /// directly is what lets the screen be small and the text large.
  testWidgets('the longest question can be read to the end', (tester) async {
    // An `AlertDialog` gives its content whatever height is left and clips
    // the rest, reporting nothing. The half that would go is the half saying
    // what the delete costs.
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  confirmEmptyTrash(context, count: 3, historyDependents: 3),
              child: const Text('Empty'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Empty'));
    await tester.pumpAndSettle();

    final message = find.textContaining('These notes hold');
    final box = tester.renderObject<RenderBox>(message);
    check(
      box.size.height,
    ).isGreaterOrEqual(box.getMaxIntrinsicHeight(box.size.width));
    // And the way out is still on the screen, not scrolled off with it.
    check(tester.getRect(find.text('Cancel')).bottom).isLessThan(480);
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

/// A checklist of two unticked items and one ticked, as the editor stores
/// one: attributes on the document, and no node type of its own
/// (`doc/adr/0007-checklists-are-a-view.md`).
Map<String, Object?> _checklistDocument() {
  final document = Document.blank(withInitialText: false)
    ..insert(
      [0],
      [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'coffee'),
        paragraphNode(text: 'bread', attributes: {'checked': true}),
      ],
    );
  document.root.updateAttributes({'checkboxes': true});
  return document.toJson();
}
