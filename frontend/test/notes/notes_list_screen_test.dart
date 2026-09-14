import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/core/theme/note_palette.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/notes/domain/note_sort_direction.dart';
import 'package:keepclone/notes/domain/note_sort_order.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/notes_search_bar.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/selection_app_bar.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/sync_screen.dart';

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

  testWithHarness('tapping the sync icon opens the screen that explains it', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.cloud_done_outlined));
    await tester.pumpAndSettle();

    // Not the account screen any more: what the icon reports is sync's, and
    // the account button is the one beside it
    // (`doc/adr/0032-what-the-app-says-about-sync.md` §6).
    check(find.byType(SyncScreen).evaluate()).isNotEmpty();
    check(find.byType(AccountScreen).evaluate()).isEmpty();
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

  testWithHarness('a card whose picture the account says is deleted lays out '
      'without it, and the card under it follows exactly', (
    tester,
    harness,
  ) async {
    // Panoramas, so the card stays short enough for the one under it to be
    // on screen whichever way the collage packs.
    NoteAttachment picture(int number) => NoteAttachment(
      ciphertextHash: '$number'.padLeft(64, 'c'),
      mime: 'image/jpeg',
      width: 1000,
      height: 150,
    );
    await harness.devicePreferencesService.setNotesListColumnCount(1);
    final below = await harness.noteService.createNote();
    await harness.noteService.updateTitle(below.id, 'Below');
    final above = await harness.noteService.createNote();
    await harness.noteService.updateTitle(above.id, 'Above');
    await harness.noteService.attach(above.id, picture(1));
    await harness.noteService.attach(above.id, picture(2));
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();
    Rect cardTitled(String title) => tester.getRect(
      find.ancestor(of: find.text(title), matching: find.byType(NoteCard)),
    );
    final gap = cardTitled('Below').top - cardTitled('Above').bottom;
    final height = cardTitled('Above').height;

    harness.services.blobStore.rememberDeletedOnAccount(
      picture(1).ciphertextHash,
    );
    await tester.pumpAndSettle();

    // The list packs from predicted heights, so a prediction left at the old
    // collage would open a gap under the card or lay the next one over it.
    check(cardTitled('Above').height).not((it) => it.equals(height));
    check(cardTitled('Below').top - cardTitled('Above').bottom).equals(gap);
    check(
      tester
          .widget<NoteCard>(
            find.ancestor(
              of: find.text('Above'),
              matching: find.byType(NoteCard),
            ),
          )
          .item
          .attachments,
    ).deepEquals([picture(2)]);
    check(find.byIcon(Icons.broken_image_outlined).evaluate()).isEmpty();
  });

  testWithHarness('a card\'s picture not on the server yet wears the mark, '
      'and loses it once the server confirms, with the list still on '
      'screen', (tester, harness) async {
    final picture = NoteAttachment(
      ciphertextHash: '1'.padLeft(64, 'c'),
      mime: 'image/jpeg',
      width: 400,
      height: 300,
    );
    final note = await harness.noteService.createNote();
    await harness.noteService.attach(note.id, picture);
    await harness.services.blobStore.storeAttached(
      ciphertextHash: picture.ciphertextHash,
      bytes: const [1, 2, 3],
    );
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();
    final card = find.byType(NoteCard);
    final height = tester.getSize(card).height;

    check(
      find.bySemanticsLabel('Not uploaded yet').evaluate(),
    ).length.equals(1);

    await harness.services.blobStore.confirmUploaded(picture.ciphertextHash);
    await tester.pumpAndSettle();

    check(find.bySemanticsLabel('Not uploaded yet').evaluate()).isEmpty();
    check(tester.getSize(card).height).equals(height);
  });

  testWithHarness('a card\'s picture the server refused as too large wears '
      'the red mark, at the same height', (tester, harness) async {
    final picture = NoteAttachment(
      ciphertextHash: '2'.padLeft(64, 'c'),
      mime: 'image/jpeg',
      width: 400,
      height: 300,
    );
    final note = await harness.noteService.createNote();
    await harness.noteService.attach(note.id, picture);
    await harness.services.blobStore.storeAttached(
      ciphertextHash: picture.ciphertextHash,
      bytes: const [1, 2, 3],
    );
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();
    final height = tester.getSize(find.byType(NoteCard)).height;

    await harness.services.blobStore.markTooLarge(picture.ciphertextHash);
    await tester.pumpAndSettle();

    check(
      find.bySemanticsLabel('Too large to upload').evaluate(),
    ).length.equals(1);
    check(tester.getSize(find.byType(NoteCard)).height).equals(height);
  });

  testWithHarness('a note with an edit a full account has no room for wears '
      'the grey mark, and loses it when there is room', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.noteService.updateTitle(note.id, 'Groceries');
    await harness.snapshotQueue.flushAll();
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();
    const sentence = 'Not synced: your account is out of storage.';

    harness.syncModule.reportAccountStorage(full: true, figure: null);
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(
      harness.syncModule.status.value.waitingRecordIds,
    ).deepEquals([note.id]);
    final mark = find.byIcon(Icons.cloud_off_outlined);
    check(mark.evaluate()).length.equals(1);
    // The reason is on the mark rather than only in its colour.
    check(tester.widget<Icon>(mark).semanticLabel).equals(sentence);

    harness.syncModule.reportAccountStorage(full: false, figure: null);
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.cloud_off_outlined).evaluate()).isEmpty();
  });

  testWithHarness('pinning a note puts no pin icon on its card', (
    tester,
    harness,
  ) async {
    // A card says nothing about pinned state, in either direction: the
    // control is the editor's, and what says a note is pinned is the section
    // it sits in rather than a marker on the card.
    final note = await harness.noteService.createNote();
    await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await harness.noteService.togglePinned(note.id);
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.push_pin).evaluate()).isEmpty();
    check(find.byIcon(Icons.push_pin_outlined).evaluate()).isEmpty();
  });

  group('choosing the order the list runs in', () {
    /// Two notes the alphabet disagrees with the clock about: 'Apple' is
    /// written first and so is the older of the two.
    ///
    /// The title axis is what these tests flip, and deliberately: it is the
    /// only one of the three that breaks its ties, so two notes created in
    /// the same second have one order here rather than whichever one SQLite
    /// felt like. Seeding stamps a second apart is `note_service_test.dart`'s
    /// job, where a query can be awaited.
    Future<void> twoNotes(WidgetTester tester, TestHarness harness) async {
      await _noteTitled(harness, 'Apple');
      await _noteTitled(harness, 'Zebra');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
    }

    /// Opens the sort sheet from the search bar, as a user reaches it.
    Future<void> openTheSheet(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Sort order'));
      await tester.pumpAndSettle();
    }

    Future<void> pickOrder(WidgetTester tester, String label) async {
      await openTheSheet(tester);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    /// The cards in the order the list built them, which is the order the
    /// query handed over.
    List<String> titlesOnScreen(WidgetTester tester) => [
      for (final card in tester.widgetList<NoteCard>(find.byType(NoteCard)))
        card.item.note.title,
    ];

    testWithHarness('another row picks that order at its own direction', (
      tester,
      harness,
    ) async {
      // The list starts on manual, and a direction carried across from any
      // other row would hand back Z to A here.
      await twoNotes(tester, harness);

      await pickOrder(tester, 'Title');

      check(titlesOnScreen(tester)).deepEquals(['Apple', 'Zebra']);
    });

    testWithHarness('the row already in force turns the list around', (
      tester,
      harness,
    ) async {
      await twoNotes(tester, harness);
      await pickOrder(tester, 'Title');

      await pickOrder(tester, 'Title');

      check(titlesOnScreen(tester)).deepEquals(['Zebra', 'Apple']);
    });

    testWithHarness('and so does the arrow that row carries', (
      tester,
      harness,
    ) async {
      await twoNotes(tester, harness);
      await pickOrder(tester, 'Title');

      await openTheSheet(tester);
      // Named by what pressing it would do, which is also how a user reads
      // it: the arrow shows A to Z is in force and offers the other one.
      await tester.tap(find.byTooltip('Sort Z to A'));
      await tester.pumpAndSettle();

      check(titlesOnScreen(tester)).deepEquals(['Zebra', 'Apple']);
    });

    testWithHarness('only the row in force carries an arrow', (
      tester,
      harness,
    ) async {
      // One on any other row would state a direction the list is not
      // running in.
      await twoNotes(tester, harness);
      await pickOrder(tester, 'Last edited');

      await openTheSheet(tester);

      check(find.byIcon(Icons.arrow_downward).evaluate()).length.equals(1);
      check(find.byIcon(Icons.arrow_upward).evaluate()).isEmpty();
    });

    testWithHarness('the manual row carries none, in force or not', (
      tester,
      harness,
    ) async {
      // It is the order the user dragged the notes into, so an arrow would
      // offer a reversal with nothing to mean.
      await twoNotes(tester, harness);

      await openTheSheet(tester);

      check(find.byIcon(Icons.arrow_downward).evaluate()).isEmpty();
      check(find.byIcon(Icons.arrow_upward).evaluate()).isEmpty();
    });

    testWithHarness('and a tap on it while it is in force changes nothing', (
      tester,
      harness,
    ) async {
      await twoNotes(tester, harness);
      final before = titlesOnScreen(tester);

      await pickOrder(tester, 'Manual');

      check(titlesOnScreen(tester)).deepEquals(before);
    });
  });

  group('the list opens in what this device was left in', () {
    /// The two notes the alphabet and the clock disagree about, and the
    /// screen pumped only as far as the caller asks. Nothing settles here:
    /// what these tests are about is which frames exist, not the last one.
    Future<void> twoNotes(WidgetTester tester, TestHarness harness) async {
      await _noteTitled(harness, 'Apple');
      await _noteTitled(harness, 'Zebra');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    }

    List<String> titlesOnScreen(WidgetTester tester) => [
      for (final card in tester.widgetList<NoteCard>(find.byType(NoteCard)))
        card.item.note.title,
    ];

    /// The titles on the first frame that shows a card at all.
    ///
    /// The assertion the restore exists for: the stored order has to be in
    /// force before the query runs, so a list that flashed the manual order
    /// on its way to the title one fails here rather than settling into the
    /// right answer and hiding it.
    Future<List<String>> titlesOnTheFirstFrameWithCards(
      WidgetTester tester,
    ) async {
      for (var frame = 0; frame < 20; frame++) {
        final titles = titlesOnScreen(tester);
        if (titles.isNotEmpty) return titles;
        await tester.pump();
      }
      return const [];
    }

    testWithHarness('the first cards are already in the stored order', (
      tester,
      harness,
    ) async {
      // Manual puts the newer note first -- every note is minted above the
      // one before it -- so this is the opposite of what an unrestored list
      // would have shown.
      await harness.devicePreferencesService.setNotesListOrder(
        NoteSortOrder.title,
        NoteSortDirection.ascending,
      );

      await twoNotes(tester, harness);

      check(
        await titlesOnTheFirstFrameWithCards(tester),
      ).deepEquals(['Apple', 'Zebra']);
      await tester.pumpAndSettle();
    });

    testWithHarness('the stored direction is the one the sheet reports', (
      tester,
      harness,
    ) async {
      await harness.devicePreferencesService.setNotesListOrder(
        NoteSortOrder.title,
        NoteSortDirection.descending,
      );
      await twoNotes(tester, harness);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Sort order'));
      await tester.pumpAndSettle();

      // Only the row in force carries an arrow, and it states the direction
      // the list is running in.
      check(find.byIcon(Icons.arrow_downward).evaluate()).length.equals(1);
      check(find.byTooltip('Sort A to Z').evaluate()).isNotEmpty();
    });

    testWithHarness('the stored column count is the one it draws', (
      tester,
      harness,
    ) async {
      await harness.devicePreferencesService.setNotesListColumnCount(1);

      await twoNotes(tester, harness);
      await tester.pumpAndSettle();

      check(
        tester.widget<NotesSearchBar>(find.byType(NotesSearchBar)).columnCount,
      ).equals(1);
    });

    testWithHarness('a device nobody has told opens on manual and two', (
      tester,
      harness,
    ) async {
      await twoNotes(tester, harness);
      await tester.pumpAndSettle();

      check(titlesOnScreen(tester)).deepEquals(['Zebra', 'Apple']);
      check(
        tester.widget<NotesSearchBar>(find.byType(NotesSearchBar)).columnCount,
      ).equals(2);
    });

    testWithHarness('choosing an order writes it to this device', (
      tester,
      harness,
    ) async {
      await twoNotes(tester, harness);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Sort order'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title'));
      await tester.pumpAndSettle();

      final stored = await harness.devicePreferencesService
          .notesListPreferences();
      check(stored.sortOrder).equals(NoteSortOrder.title);
      check(stored.sortDirection).equals(NoteSortDirection.ascending);
    });

    testWithHarness('going to one column writes that to this device', (
      tester,
      harness,
    ) async {
      await twoNotes(tester, harness);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Single column'));
      await tester.pumpAndSettle();

      check(
        (await harness.devicePreferencesService.notesListPreferences())
            .columnCount,
      ).equals(1);
    });
  });

  group('dragging a card into a new position', () {
    /// Three notes, newest first -- which is the manual order the list
    /// starts on, since everything this device makes is minted at the top.
    Future<Map<String, Note>> threeNotes(
      WidgetTester tester,
      TestHarness harness,
    ) async {
      final notes = {
        for (final title in const ['Bottom', 'Middle', 'Top'])
          title: await _noteTitled(harness, title),
      };
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      return notes;
    }

    /// Presses [title] long enough to select it, then keeps holding and
    /// moves to [onto]'s place before letting go -- the one gesture the
    /// whole feature is.
    ///
    /// Returns the gesture so a caller can assert mid-drag before dropping.
    Future<TestGesture> dragCard(
      WidgetTester tester,
      String title, {
      required Offset by,
    }) async {
      final gesture = await tester.startGesture(
        tester.getCenter(_cardTitled(title)),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
      // In two steps, because the first is what turns the press into a drag
      // and the second is what aims it.
      await gesture.moveBy(const Offset(0, kTouchSlop + 1));
      await tester.pump();
      await gesture.moveBy(by - const Offset(0, kTouchSlop + 1));
      await tester.pump();
      return gesture;
    }

    /// How far a card has to travel to be dropped clear of the last one.
    ///
    /// Past its centre and not onto it: the bottom half of a card inserts
    /// after it and the top half before, so a drop aimed at a centre is the
    /// one gesture whose outcome reads either way
    /// (`layout/masonry_layout.dart`).
    double travelPastBottom(WidgetTester tester) =>
        tester.getCenter(_cardTitled('Bottom')).dy -
        tester.getCenter(_cardTitled('Top')).dy +
        tester.getSize(_cardTitled('Bottom')).height / 2;

    /// The titles in the order the list built its cards, which is the order
    /// the query -- or the preview -- handed over.
    List<String> titlesOnScreen(WidgetTester tester) => [
      for (final card in tester.widgetList<NoteCard>(find.byType(NoteCard)))
        card.item.note.title,
    ];

    testWithHarness('a card dropped lower down stays there', (
      tester,
      harness,
    ) async {
      await threeNotes(tester, harness);

      final gesture = await dragCard(
        tester,
        'Top',
        by: Offset(0, travelPastBottom(tester)),
      );
      await gesture.up();
      await tester.pumpAndSettle();

      // Asserted after the query has come back, so this is the order the
      // rank produced and not the preview the drop was holding.
      check(titlesOnScreen(tester)).deepEquals(['Middle', 'Bottom', 'Top']);
    });

    testWithHarness('and the drag writes one rank, for the note that moved', (
      tester,
      harness,
    ) async {
      // The whole reason ranks are strings: a drop is one row and one
      // record, never a renumbering pass over the neighbours
      // (`doc/adr/0015-ordering-via-rank-strings.md`).
      final notes = await threeNotes(tester, harness);
      final before = await _ranksOf(harness, notes);

      final gesture = await dragCard(
        tester,
        'Top',
        by: Offset(0, travelPastBottom(tester)),
      );
      await gesture.up();
      await tester.pumpAndSettle();

      final after = await _ranksOf(harness, notes);
      check(after['Middle']).equals(before['Middle']);
      check(after['Bottom']).equals(before['Bottom']);
      check(after['Top']).not((rank) => rank.equals(before['Top']));
    });

    testWithHarness('the others move aside while the finger is still down', (
      tester,
      harness,
    ) async {
      // The preview is the packing itself: the section re-packs with the
      // dragged card at the target, and the gap that opens is what says
      // where it would land.
      await threeNotes(tester, harness);

      final gesture = await dragCard(
        tester,
        'Top',
        by: Offset(0, travelPastBottom(tester)),
      );

      // Four cards for three notes: the section in its preview order, the
      // dragged one unpainted in the slot it would land in, and the card
      // under the finger on the overlay after it.
      check(
        titlesOnScreen(tester),
      ).deepEquals(['Middle', 'Bottom', 'Top', 'Top']);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWithHarness('and multi-select ends as the drag takes over', (
      tester,
      harness,
    ) async {
      // One gesture, two outcomes: the press selected the card, and moving
      // it says the user meant the other one.
      await threeNotes(tester, harness);

      final gesture = await dragCard(
        tester,
        'Top',
        by: const Offset(0, kTouchSlop + 40),
      );

      check(find.byType(SelectionAppBar).evaluate()).isEmpty();
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWithHarness('a drag that ends where it began writes nothing', (
      tester,
      harness,
    ) async {
      final notes = await threeNotes(tester, harness);
      final before = await _ranksOf(harness, notes);

      final gesture = await dragCard(
        tester,
        'Top',
        by: const Offset(0, kTouchSlop + 2),
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(await _ranksOf(harness, notes)).deepEquals(before);
    });

    testWithHarness('a long press without one still selects', (
      tester,
      harness,
    ) async {
      // The drag escalates out of the press; it does not replace it.
      await threeNotes(tester, harness);

      await tester.longPress(_cardTitled('Top'));
      await tester.pumpAndSettle();

      check(find.byType(SelectionAppBar).evaluate()).isNotEmpty();
    });

    testWithHarness('no card offers a drag under another order', (
      tester,
      harness,
    ) async {
      // Nothing on screen explains it, which is deliberate: the drag simply
      // is not there, and the long press still selects.
      await threeNotes(tester, harness);
      await tester.tap(find.byTooltip('Sort order'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title'));
      await tester.pumpAndSettle();

      check(_cardFor(tester, 'Top').onPressMove).isNull();
      check(_cardFor(tester, 'Top').onPressEnd).isNull();
    });

    testWithHarness('nor in the archive', (tester, harness) async {
      final top = await _noteTitled(harness, 'Top');
      await harness.noteService.setArchived([top.id], archived: true);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text('Archive'),
        ),
      );
      await tester.pumpAndSettle();

      check(_cardFor(tester, 'Top').onPressMove).isNull();
    });

    testWithHarness('nor in a label view', (tester, harness) async {
      final top = await _noteTitled(harness, 'Top');
      final labelId = (await harness.labelService.create('work'))!;
      await harness.noteService.addLabel(noteId: top.id, labelId: labelId);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(Drawer), matching: find.text('work')),
      );
      await tester.pumpAndSettle();

      check(_cardFor(tester, 'Top').onPressMove).isNull();
    });

    testWithHarness('and the main list under manual order does', (
      tester,
      harness,
    ) async {
      // The other side of the same assertion: three views say no, and this
      // is the one that has to say yes.
      await threeNotes(tester, harness);

      check(_cardFor(tester, 'Top').onPressMove).isNotNull();
      check(_cardFor(tester, 'Top').onPressEnd).isNotNull();
    });
  });

  group('the list puts its pinned notes in a section of their own', () {
    testWithHarness('pinning a note puts it under the pinned header', (
      tester,
      harness,
    ) async {
      // The whole point of the sections, and the assertion `F050` gave up
      // when it took the pin icon off the card: pinning has to be visible in
      // the list, and the header is now what makes it so.
      final milk = await _noteTitled(harness, 'Milk');
      await _noteTitled(harness, 'Bread');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      await harness.noteService.togglePinned(milk.id);
      await tester.pumpAndSettle();

      check(find.text('Pinned').evaluate()).isNotEmpty();
      check(find.text('Others').evaluate()).isNotEmpty();
      // Above the header that names what comes after it — which is what
      // fails if a section ever renders the whole list rather than its own
      // half of it.
      check(
        _topOf(tester, _cardTitled('Milk')),
      ).isLessThan(_topOf(tester, find.text('Others')));
      check(
        _topOf(tester, find.text('Others')),
      ).isLessThan(_topOf(tester, _cardTitled('Bread')));
    });

    testWithHarness('a list with nothing pinned shows no headers', (
      tester,
      harness,
    ) async {
      // The common case: most accounts have nothing pinned, and they get the
      // flat list they had before there were sections.
      await _noteTitled(harness, 'Milk');
      await _noteTitled(harness, 'Bread');

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      check(find.text('Pinned').evaluate()).isEmpty();
      check(find.text('Others').evaluate()).isEmpty();
      check(find.byType(NoteCard).evaluate()).length.equals(2);
      // And the same geometry as before there were sections: the padding
      // moved from the grid onto a sliver around it, which is exactly the
      // kind of move that regresses the case most accounts are in.
      final viewport = tester.getRect(find.byType(CustomScrollView));
      check(
        _topOf(tester, _cardTitled('Milk')),
      ).equals(viewport.top + _gridPadding);
    });

    testWithHarness('a list with everything pinned shows no others header', (
      tester,
      harness,
    ) async {
      // A header over an empty grid would claim there is more below it.
      final milk = await _noteTitled(harness, 'Milk');
      final bread = await _noteTitled(harness, 'Bread');
      await harness.noteService.togglePinned(milk.id);
      await harness.noteService.togglePinned(bread.id);

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      check(find.text('Pinned').evaluate()).isNotEmpty();
      check(find.text('Others').evaluate()).isEmpty();
      check(find.byType(NoteCard).evaluate()).length.equals(2);
    });

    testWithHarness('the archive view sections its pinned notes too', (
      tester,
      harness,
    ) async {
      // A note keeps its pin when it is archived — `NoteService` writes only
      // `archived` — so the archive can hold pinned notes and says which
      // they are. Keep unarchives on pin instead; that is a domain question
      // and not this screen's to answer.
      final milk = await _noteTitled(harness, 'Milk');
      final bread = await _noteTitled(harness, 'Bread');
      await harness.noteService.toggleArchived(milk.id);
      await harness.noteService.toggleArchived(bread.id);
      await harness.noteService.togglePinned(milk.id);

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();

      check(find.text('Pinned').evaluate()).isNotEmpty();
      check(
        _topOf(tester, _cardTitled('Milk')),
      ).isLessThan(_topOf(tester, find.text('Others')));
    });
  });

  group('selecting notes on the list', () {
    /// Enters multi-select the way a user does, and on the card they meant.
    Future<void> longPress(WidgetTester tester, String title) async {
      await tester.longPress(_cardTitled(title));
      await tester.pumpAndSettle();
    }

    Future<void> tapCard(WidgetTester tester, String title) async {
      await tester.tap(_cardTitled(title));
      await tester.pumpAndSettle();
    }

    /// The count on the selection bar, or null when the bar is not up.
    String? selectionCount(WidgetTester tester) {
      final bar = find.byType(SelectionAppBar);
      if (bar.evaluate().isEmpty) return null;
      final title = find.descendant(of: bar, matching: find.byType(Text));
      return tester.widget<Text>(title.first).data;
    }

    /// Opens the overflow and picks one of its entries.
    Future<void> chooseFromMore(WidgetTester tester, String entry) async {
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
    }

    /// Two notes on the list, one long-pressed and both selected.
    Future<List<Note>> selectBoth(
      WidgetTester tester,
      TestHarness harness,
    ) async {
      final milk = await _noteTitled(harness, 'Milk');
      final bread = await _noteTitled(harness, 'Bread');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await longPress(tester, 'Milk');
      await tapCard(tester, 'Bread');
      return [milk, bread];
    }

    /// The note as it now stands. A future read rather than the stream the
    /// screen watches: awaiting a drift stream in a widget test deadlocks
    /// against the fake clock (`frontend/doc/architecture/testing.md`).
    Future<Note> stored(TestHarness harness, Note note) async =>
        (await harness.noteService.getNote(note.id))!;

    testWithHarness('a long press selects the card it was on', (
      tester,
      harness,
    ) async {
      await _noteTitled(harness, 'Milk');
      await _noteTitled(harness, 'Bread');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      await longPress(tester, 'Milk');

      check(selectionCount(tester)).equals('1');
      check(_cardFor(tester, 'Milk').selected).isTrue();
      check(_cardFor(tester, 'Bread').selected).isFalse();
      // The search bar and the button that makes notes both go: every
      // control on screen now acts on the selection.
      check(find.byType(NotesSearchBar).evaluate()).isEmpty();
      check(find.byType(FloatingActionButton).evaluate()).isEmpty();
    });

    testWithHarness('a tap while selecting adds a note instead of opening it', (
      tester,
      harness,
    ) async {
      await selectBoth(tester, harness);

      check(selectionCount(tester)).equals('2');
      check(find.byType(NoteEditorScreen).evaluate()).isEmpty();
    });

    testWithHarness('and a second tap takes it back out', (
      tester,
      harness,
    ) async {
      await selectBoth(tester, harness);

      await tapCard(tester, 'Bread');

      check(selectionCount(tester)).equals('1');
      check(_cardFor(tester, 'Bread').selected).isFalse();
    });

    testWithHarness('deselecting the last note leaves multi-select', (
      tester,
      harness,
    ) async {
      // Keep's rule: a bar over nothing offers actions with no subject.
      await selectBoth(tester, harness);

      await tapCard(tester, 'Bread');
      await tapCard(tester, 'Milk');

      check(find.byType(SelectionAppBar).evaluate()).isEmpty();
      check(find.byType(NotesSearchBar).evaluate()).isNotEmpty();
    });

    testWithHarness('close leaves it with nothing selected', (
      tester,
      harness,
    ) async {
      await selectBoth(tester, harness);

      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();

      check(find.byType(SelectionAppBar).evaluate()).isEmpty();
      check(_cardFor(tester, 'Milk').selected).isFalse();
    });

    testWithHarness('the system back gesture does too, and keeps the screen', (
      tester,
      harness,
    ) async {
      await selectBoth(tester, harness);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      check(find.byType(SelectionAppBar).evaluate()).isEmpty();
      check(find.byType(NotesListScreen).evaluate()).isNotEmpty();
    });

    testWithHarness('a tap after leaving opens the note again', (
      tester,
      harness,
    ) async {
      // The tap has two meanings and only one of them may survive the
      // selection it belonged to.
      await selectBoth(tester, harness);
      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();

      await tapCard(tester, 'Milk');

      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
    });

    testWithHarness('pinning the selection moves it under the pinned header', (
      tester,
      harness,
    ) async {
      final notes = await selectBoth(tester, harness);

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      check(find.text('Pinned').evaluate()).isNotEmpty();
      for (final note in notes) {
        check((await stored(harness, note)).pinned).isTrue();
      }
      // No control came back onto the card to say so: the section is what
      // says it, and the bar is what did it.
      check(find.byIcon(Icons.push_pin_outlined).evaluate()).isEmpty();
    });

    testWithHarness('a mixed selection pins rather than inverting itself', (
      tester,
      harness,
    ) async {
      // Ten toggles over a mixed selection invert each note instead of
      // doing what the user pressed. The control sets a value.
      final milk = await _noteTitled(harness, 'Milk');
      final bread = await _noteTitled(harness, 'Bread');
      await harness.noteService.togglePinned(milk.id);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await longPress(tester, 'Milk');
      await tapCard(tester, 'Bread');

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      check((await stored(harness, milk)).pinned).isTrue();
      check((await stored(harness, bread)).pinned).isTrue();
    });

    testWithHarness('a selection that is all pinned offers to unpin it', (
      tester,
      harness,
    ) async {
      final notes = await selectBoth(tester, harness);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      check(find.byTooltip('Unpin').evaluate()).isNotEmpty();
      await tester.tap(find.byTooltip('Unpin'));
      await tester.pumpAndSettle();

      for (final note in notes) {
        check((await stored(harness, note)).pinned).isFalse();
      }
    });

    testWithHarness('colouring the selection paints every note in it', (
      tester,
      harness,
    ) async {
      final notes = await selectBoth(tester, harness);

      await tester.tap(find.byTooltip('Colour'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Coral'));
      await tester.pumpAndSettle();

      for (final note in notes) {
        check(
          (await stored(harness, note)).colour,
        ).equals(NotePalette.swatches.first.value);
      }
    });

    testWithHarness('labelling it opens the label screen over both notes', (
      tester,
      harness,
    ) async {
      await selectBoth(tester, harness);

      await tester.tap(find.byTooltip('Label'));
      await tester.pumpAndSettle();

      check(find.text('Label 2 notes').evaluate()).isNotEmpty();
    });

    testWithHarness('archiving it takes both notes out and offers an undo', (
      tester,
      harness,
    ) async {
      await selectBoth(tester, harness);

      await chooseFromMore(tester, 'Archive');

      check(find.text('2 notes archived').evaluate()).isNotEmpty();
      check(find.text('No notes yet').evaluate()).isNotEmpty();
      // The notes left the view, so the selection emptied itself with them.
      check(find.byType(SelectionAppBar).evaluate()).isEmpty();

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(find.byType(NoteCard).evaluate()).length.equals(2);
    });

    testWithHarness('deleting it asks first, naming the retention window', (
      tester,
      harness,
    ) async {
      final notes = await selectBoth(tester, harness);

      await chooseFromMore(tester, 'Delete');

      check(find.text('Delete 2 notes?').evaluate()).isNotEmpty();
      check(find.textContaining('after 7 days').evaluate()).isNotEmpty();
      // Nothing has happened yet, which is what makes the question worth
      // asking.
      for (final note in notes) {
        check((await stored(harness, note)).trashedAt).isNull();
      }
    });

    testWithHarness('deleting names what the copies of the selection lose', (
      tester,
      harness,
    ) async {
      final milk = await _noteTitled(harness, 'Milk');
      await _noteTitled(harness, 'Bread');
      await _aCopyOf(harness, milk.id);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await longPress(tester, 'Milk');
      await tapCard(tester, 'Bread');

      await chooseFromMore(tester, 'Delete');

      check(
        find
            .textContaining(
              'These notes hold the earlier versions of 1 other note that '
              'was split off them.',
            )
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('a copy going with the note it came from does not count', (
      tester,
      harness,
    ) async {
      // Afterwards nothing live is left to have lost anything, so there is
      // nothing to warn about.
      final milk = await _noteTitled(harness, 'Milk');
      await _aCopyOf(harness, milk.id);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await longPress(tester, 'Milk');
      await tapCard(tester, 'Milk, my version');

      await chooseFromMore(tester, 'Delete');

      check(find.text('Delete 2 notes?').evaluate()).isNotEmpty();
      check(
        find.textContaining('the earlier versions of').evaluate(),
      ).isEmpty();
    });

    testWithHarness('and then trashes both, with an undo', (
      tester,
      harness,
    ) async {
      final notes = await selectBoth(tester, harness);
      await chooseFromMore(tester, 'Delete');

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(find.text('2 notes moved to trash').evaluate()).isNotEmpty();
      for (final note in notes) {
        check((await stored(harness, note)).trashedAt).isNotNull();
      }

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      for (final note in notes) {
        check((await stored(harness, note)).trashedAt).isNull();
      }
      check(find.byType(NoteCard).evaluate()).length.equals(2);
    });

    testWithHarness('cancelling the question leaves the selection alone', (
      tester,
      harness,
    ) async {
      final notes = await selectBoth(tester, harness);
      await chooseFromMore(tester, 'Delete');

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      for (final note in notes) {
        check((await stored(harness, note)).trashedAt).isNull();
      }
      check(selectionCount(tester)).equals('2');
    });

    testWithHarness('a selection of one asks the question in the singular', (
      tester,
      harness,
    ) async {
      // The same sentence the editor asks: what is being deleted is one
      // note, and counting it would read as a different act.
      await _noteTitled(harness, 'Milk');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await longPress(tester, 'Milk');

      await chooseFromMore(tester, 'Delete');

      check(find.text('Delete note?').evaluate()).isNotEmpty();
    });

    testWithHarness('the archive selects too, and its menu unarchives', (
      tester,
      harness,
    ) async {
      // One control reading the view it is in, rather than a second entry
      // that is wrong in one of them.
      final milk = await _noteTitled(harness, 'Milk');
      final bread = await _noteTitled(harness, 'Bread');
      await harness.noteService.setArchived([
        milk.id,
        bread.id,
      ], archived: true);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();

      await longPress(tester, 'Milk');
      await tapCard(tester, 'Bread');
      await chooseFromMore(tester, 'Unarchive');

      check(find.text('2 notes unarchived').evaluate()).isNotEmpty();
      for (final note in [milk, bread]) {
        check((await stored(harness, note)).archived).isFalse();
      }
    });

    testWithHarness('a label view selects the same way the main list does', (
      tester,
      harness,
    ) async {
      // One screen serves all three views, so this is free once selection
      // exists -- and free is not the same as covered.
      final milk = await _noteTitled(harness, 'Milk');
      final labelId = (await harness.labelService.create('work'))!;
      await harness.noteService.addLabel(noteId: milk.id, labelId: labelId);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      // The drawer's entry, not the chip of the same name on the card
      // behind it.
      await tester.tap(
        find.descendant(of: find.byType(Drawer), matching: find.text('work')),
      );
      await tester.pumpAndSettle();

      await longPress(tester, 'Milk');

      check(selectionCount(tester)).equals('1');
    });

    testWithHarness('the drawer is out of reach while a selection is on', (
      tester,
      harness,
    ) async {
      // Which is how a selection stays in the view it was made in: the
      // archive and the main list are different sets of notes, and a
      // selection carried across is a selection of notes nobody can see.
      // The edge swipe goes too, because it would fight the long press.
      await selectBoth(tester, harness);

      check(find.byTooltip('Open navigation menu').evaluate()).isEmpty();
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      check(scaffold.drawerEnableOpenDragGesture).isFalse();
    });

    testWithHarness('a note trashed elsewhere drops out of the selection', (
      tester,
      harness,
    ) async {
      // The count must never read higher than what is on screen, and the
      // next press must not reach a note that has left the list.
      final milk = await _noteTitled(harness, 'Milk');
      await _noteTitled(harness, 'Bread');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await longPress(tester, 'Milk');
      await tapCard(tester, 'Bread');

      await harness.noteService.trash(milk.id);
      await tester.pumpAndSettle();

      check(selectionCount(tester)).equals('1');
    });

    testWithHarness('the bar offers archive and delete, and nothing else', (
      tester,
      harness,
    ) async {
      // No copy: there is no user-facing copy operation in this app, and a
      // disabled row would promise one.
      await selectBoth(tester, harness);

      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();

      check(
        find.byWidgetPredicate((widget) => widget is PopupMenuItem).evaluate(),
      ).length.equals(2);
      check(find.text('Archive').evaluate()).isNotEmpty();
      check(find.text('Delete').evaluate()).isNotEmpty();
      check(find.textContaining('Copy').evaluate()).isEmpty();
      check(find.textContaining('Duplicate').evaluate()).isEmpty();
    });
  });

  group('the list lays itself out from the heights of its cards', () {
    testWithHarness('a short note gets a shorter card than a long one', (
      tester,
      harness,
    ) async {
      // The criterion the layout exists for. Both cards are on screen at
      // once, so this is the difference a user sees rather than one
      // measured off two separate runs.
      await _noteTitled(harness, 'Milk');
      await _noteTitled(harness, _longTitle);

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      final short = _cardHeightOf(tester, 'Milk');
      final tall = _cardHeightOf(tester, _longTitle);
      check(tall).isGreaterThan(short);
    });

    testWithHarness('typing a body into a note grows its card', (
      tester,
      harness,
    ) async {
      // The path that broke on a device: writing a body writes the document
      // row and leaves the note row alone, so nothing about the *note*
      // changes. A layout that took the note's timestamp for "the content
      // changed" kept the card at the height it had when it was empty, and
      // ten lines of new text overflowed it.
      final note = await harness.noteService.createNote();
      await harness.noteService.updateTitle(note.id, 'Shopping');
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      final whenEmpty = _cardHeightOf(tester, 'Shopping');

      await _writeBody(harness, note.id, _longBody);
      await tester.pumpAndSettle();

      check(_cardHeightOf(tester, 'Shopping')).isGreaterThan(whenEmpty);
      check(tester.takeException()).isNull();
    });

    testWithHarness('a very long title is shown in full', (
      tester,
      harness,
    ) async {
      // Keep never fades a title out; it grows the card. Nothing in the
      // list bounds the title's line count, so nothing can truncate it.
      await _noteTitled(harness, _longTitle);

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      final title = tester.renderObject<RenderParagraph>(find.text(_longTitle));
      check(title.didExceedMaxLines).isFalse();
    });

    testWithHarness('raising the text scale reflows the list', (
      tester,
      harness,
    ) async {
      // The layout is recomputed off the text scale, so bigger text makes
      // taller cards rather than clipped ones.
      await _noteTitled(harness, _longTitle);
      await tester.pumpWidget(harness.wrap(_atTextScale(1)));
      await tester.pumpAndSettle();
      final atOne = _cardHeightOf(tester, _longTitle);

      await tester.pumpWidget(harness.wrap(_atTextScale(2)));
      await tester.pumpAndSettle();

      check(_cardHeightOf(tester, _longTitle)).isGreaterThan(atOne);
      check(tester.takeException()).isNull();
    });

    testWithHarness('only the cards near the viewport are built', (
      tester,
      harness,
    ) async {
      // What a masonry over a `SliverGrid` buys over a column of columns:
      // the number of cards built follows the viewport and its cache
      // extent, not the size of the account.
      for (var index = 0; index < 200; index++) {
        await _noteTitled(harness, 'Note $index');
      }

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      final built = find.byType(NoteCard).evaluate().length;
      check(built)
        ..isGreaterThan(0)
        ..isLessThan(40);
    });

    testWithHarness('the scroll extent does not move as the list scrolls', (
      tester,
      harness,
    ) async {
      // An extent extrapolated from the cards on screen moves as taller ones
      // come into view, and the scrollbar is then wrong everywhere but at
      // the end. The layout knows the packed height outright, and the short
      // notes are all in front of the long ones so an extrapolation from the
      // top would be badly out.
      await _sixtyNotes(harness);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      final position = _listPosition(tester);
      final fromTheTop = position.maxScrollExtent;

      position.jumpTo(fromTheTop / 2);
      await tester.pumpAndSettle();

      check(position.maxScrollExtent).equals(fromTheTop);
    });

    testWithHarness('a jump to the end lands exactly on the last card', (
      tester,
      harness,
    ) async {
      // What an exact extent is worth to the user: no dead space under the
      // deepest card, and none of it cut off either.
      await _sixtyNotes(harness);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      final position = _listPosition(tester);

      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();

      final viewport = tester.getRect(find.byType(CustomScrollView));
      check(_deepestCardBottom(tester)).equals(viewport.bottom - _gridPadding);
    });
  });
}

/// The padding the notes list puts around its grid, which is what separates
/// the deepest card from the bottom of the viewport at the end of a scroll.
const _gridPadding = 12.0;

/// Enough notes to scroll several screens, with every short one in front of
/// every long one so the cards on screen at the top say nothing useful about
/// how tall the rest of the list is.
Future<void> _sixtyNotes(TestHarness harness) async {
  for (var index = 0; index < 60; index++) {
    final long = index >= 40;
    await _noteTitled(harness, long ? '$_longTitle $index' : 'Note $index');
  }
}

/// How far down the deepest card the grid has built reaches. In a masonry
/// that is not the last card, so every built card is asked.
double _deepestCardBottom(WidgetTester tester) {
  final cards = find.byType(NoteCard);
  var deepest = 0.0;
  for (var index = 0; index < cards.evaluate().length; index++) {
    final bottom = tester.getRect(cards.at(index)).bottom;
    if (bottom > deepest) deepest = bottom;
  }
  return deepest;
}

/// The list's own scroll position, and not the drawer's or the app bar's.
///
/// One scroll view holds every section, so this is the position whether the
/// list is sectioned or flat.
ScrollPosition _listPosition(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byType(CustomScrollView),
    matching: find.byType(Scrollable),
  );
  return tester.state<ScrollableState>(scrollable).position;
}

/// A title long enough to wrap several times in a column of this list.
const _longTitle =
    'A title that goes on for a great many words indeed, because Keep lets '
    'one, and the card grows to hold every last one of them rather than '
    'fading the rest of the sentence out where nobody can read it';

/// The list at a system font scale, keeping the rest of the media query as
/// it was.
///
/// The tree's shape does not change with the scale, so the state that holds
/// the layout survives the second pump and the reflow goes through
/// `didChangeDependencies` rather than through a fresh state.
Widget _atTextScale(double scale) => Builder(
  builder: (context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(textScaler: TextScaler.linear(scale)),
      child: const NotesListScreen(),
    );
  },
);

/// Enough body text to fill the ten lines a card keeps for a preview.
const _longBody =
    'A body long enough to run past the ten lines the card keeps for it, and '
    'then some more, so that the line count is what stops the text rather '
    'than the words running out. It goes on, and on, and on, past anything '
    'a person would write in a first paragraph.';

/// Writes a note's document the way the editor does, so the preview the
/// card reads is derived rather than handed over.
Future<void> _writeBody(TestHarness harness, String noteId, String text) async {
  final document = Document.blank()..insert([0], [paragraphNode(text: text)]);
  await harness.noteService.recordTransaction(
    noteId: noteId,
    documentJson: document.toJson(),
  );
}

/// A note the list can tell apart, titled through the service so the whole
/// query the screen reads is exercised.
Future<Note> _noteTitled(TestHarness harness, String title) async {
  final note = await harness.noteService.createNote();
  await harness.noteService.updateTitle(note.id, title);
  return note;
}

/// The copy "keep both" mints off [noteId], which is a note of its own from
/// there on (`doc/adr/0027-fork-detection-and-resolution.md` §4).
Future<void> _aCopyOf(TestHarness harness, String noteId) async {
  final now = DateTime.now();
  await harness.noteService.keepBoth(
    noteId,
    NoteSnapshot(
      rank: 'n',
      title: 'Milk, my version',
      pinned: false,
      archived: false,
      labelIds: const [],
      createdAt: now,
      updatedAt: now,
      document: null,
    ),
    basedOn: 'change-1',
  );
}

/// The card showing [title], whichever section it ended up in.
Finder _cardTitled(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(NoteCard));

/// The card widget itself, for the state it was built with.
///
/// The list's own card, never the one floating under a finger: a drag draws
/// the same note twice, and `find.first` is the one in the grid.
NoteCard _cardFor(WidgetTester tester, String title) =>
    tester.widget<NoteCard>(_cardTitled(title).first);

/// The stored rank of each note, keyed the way it was handed in.
///
/// A future read rather than the list stream: awaiting a drift stream inside
/// a widget test deadlocks against the fake clock
/// (`frontend/doc/architecture/testing.md`).
Future<Map<String, String>> _ranksOf(
  TestHarness harness,
  Map<String, Note> notes,
) async {
  final ranks = <String, String>{};
  for (final entry in notes.entries) {
    final note = await harness.noteService.getNote(entry.value.id);
    ranks[entry.key] = note!.rank;
  }
  return ranks;
}

/// The height of the card showing [title], as the grid laid it out.
double _cardHeightOf(WidgetTester tester, String title) =>
    tester.getSize(_cardTitled(title)).height;

/// How far down the screen something starts, which is all the section tests
/// need: they compare a card against the header of the section below it.
double _topOf(WidgetTester tester, Finder finder) =>
    tester.getTopLeft(finder).dy;
