import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/core/theme/note_palette.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/notes/domain/checklist_order.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/domain/document_preview.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_image_source.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_grid_view.dart';
import 'package:keepclone/notes/presentation/conflict_review/conflict_review_screen.dart';
import 'package:keepclone/notes/presentation/labels/labels_screen.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/drawn_rows.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/editor_bottom_bar.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/hashtag_label_picker.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/markup_toolbar.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_checkbox.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_drag_handle.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_line_row.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_label_chips.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_line_gutter.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_selection_toolbar.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/raise_keyboard_on_tap.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';
import 'package:provider/provider.dart';

import '../support/test_blobs.dart';
import '../support/test_harness.dart';

/// The device's camera and gallery, as a test decides they behave.
///
/// The port is what makes a declined permission a state a test can be in at
/// all: no amount of poking a modern Android device gets its system photo
/// picker to refuse, because it asks for no permission in the first place.
class FakeImageSource implements NoteImageSource {
  FakeImageSource({this.gallery = const [], this.photo, this.declines = false});

  /// What the gallery hands over. Empty is a user who backed out of it.
  List<Uint8List> gallery;

  /// What the camera hands over, or null for a user who came back without
  /// taking one.
  Uint8List? photo;

  /// Whether the device refuses to open either at all.
  bool declines;

  int galleryAsks = 0;
  int cameraAsks = 0;

  @override
  Future<List<Uint8List>> pickFromGallery() async {
    galleryAsks++;
    if (declines) throw const ImageSourceDenied();
    return gallery;
  }

  @override
  Future<Uint8List?> takePhoto() async {
    cameraAsks++;
    if (declines) throw const ImageSourceDenied();
    return photo;
  }
}

/// A service that holds the note load open until the test releases it, and
/// remembers the flush its session performs on the way out.
///
/// Everything else is the real thing: only the one await the editor blocks
/// on is under the test's control, so "the screen was popped while the
/// session was still opening" becomes a state a test can actually be in.
/// The flush is the counterpart -- a session disposed after its screen is
/// gone leaves nothing else behind to look at, no widget, no listener, no
/// row, so it is the one visible sign that it was disposed at all.
class PendingNoteService extends NoteService {
  PendingNoteService(AppDatabase database, RecordGateway gateway)
    : super(
        notes: NoteRepository(database),
        documents: DocumentRepository(database),
        heldVersions: HeldNoteVersionRepository(database),
        gateway: gateway,
        transactor: DatabaseTransactor(database),
        blobStore: BlobStore(
          repository: BlobRepository(database),
          bytes: InMemoryBlobBytes(),
        ),
      );

  final Completer<Note?> _load = Completer<Note?>();
  final List<String> flushedNoteIds = [];

  @override
  Future<Note?> getNote(String id) => _load.future;

  @override
  Future<void> flushPending(String noteId) {
    flushedNoteIds.add(noteId);
    return super.flushPending(noteId);
  }

  void completeLoad(Note note) => _load.complete(note);
}

/// A service that hands an open session a version from the account on
/// demand, and answers the document read from memory.
///
/// Everything else is the real thing. Both halves are faked for the same
/// reason: what `applyRemote` publishes reaches the session through a stream
/// and a drift read, and neither completes inside a widget test's pumped
/// fake clock unless the test body is itself the thing awaiting it
/// (`frontend/doc/architecture/testing.md`). Announcing from the test puts
/// the swap `ADR-0030` performs on the near side of that line, and leaves
/// the swap itself and the screen's answer to it real.
class ArrivingVersionNoteService extends NoteService {
  ArrivingVersionNoteService(AppDatabase database, RecordGateway gateway)
    : super(
        notes: NoteRepository(database),
        documents: DocumentRepository(database),
        heldVersions: HeldNoteVersionRepository(database),
        gateway: gateway,
        transactor: DatabaseTransactor(database),
        blobStore: BlobStore(
          repository: BlobRepository(database),
          bytes: InMemoryBlobBytes(),
        ),
      );

  final StreamController<String> _arrivals =
      StreamController<String>.broadcast();

  /// What the next document read answers with, for any note.
  String? documentJson;

  @override
  Stream<String> get remoteApplies => _arrivals.stream;

  @override
  Future<String?> loadDocumentJson(String noteId) async => documentJson;

  /// Says a version of [noteId] arrived, the way `applyRemote` would.
  void announceArrival(String noteId) => _arrivals.add(noteId);

  @override
  void dispose() {
    unawaited(_arrivals.close());
    super.dispose();
  }
}

/// A screen that pushes the editor, so the editor is reached the way the app
/// reaches it rather than pumped as the root.
class _EditorLauncher extends StatelessWidget {
  const _EditorLauncher({required this.noteId});

  final String noteId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => NoteEditorScreen(noteId: noteId),
            ),
          ),
          child: const Text('open'),
        ),
      ),
    );
  }
}

void main() {
  /// Quarantines a version of the note's own record, which is what makes a
  /// note one this device may not write
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §2).
  Future<void> quarantineTheNote(TestHarness harness, String noteId) =>
      harness.quarantine.hold(
        seq: 4,
        recordId: noteId,
        kind: RecordKind.note,
        clientChangeId: 'change-1',
        envelope: '{}',
        errorType: undecryptableEnvelope,
        failedInAppVersion: '1.0.0',
      );

  /// Holds the note's queued row under [hold], the way the gate would.
  Future<void> holdTheNotesRow(
    TestHarness harness,
    String noteId,
    OutboxHold hold,
  ) async {
    await harness.snapshotQueue.flushAll();
    final rows = await harness.syncRepository.outboxRows();
    final mine = rows.where((row) => row.recordId == noteId);
    await harness.syncRepository.holdRows(mine.map((row) => row.localId), hold);
  }

  Future<void> openEditor(
    WidgetTester tester,
    TestHarness harness,
    String noteId, {
    bool justCreated = false,
  }) async {
    await harness.syncModule.refreshStatus();
    await tester.pumpWidget(
      harness.wrap(NoteEditorScreen(noteId: noteId, justCreated: justCreated)),
    );
    // The editor asks for focus in a post-frame callback, so a settled pump
    // is what makes it observable at all.
    await tester.pumpAndSettle();
  }

  /// Opens the editor with a keyboard [height] logical pixels tall in front
  /// of it.
  ///
  /// The inset is injected with a `MediaQuery` rather than with
  /// `tester.view.viewInsets`, whose `FakeViewPadding` is in physical pixels
  /// and would be silently scaled by the view's `devicePixelRatio`. The
  /// screen reads the inset through `MediaQuery` and the `Scaffold` leaves it
  /// intact for the slot the strip sits in, so this is the same value the
  /// platform would deliver.
  Future<void> openEditorUnderKeyboard(
    WidgetTester tester,
    TestHarness harness,
    String noteId, {
    required double height,
    bool justCreated = false,
  }) async {
    await harness.syncModule.refreshStatus();
    await tester.pumpWidget(
      harness.wrap(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(viewInsets: EdgeInsets.only(bottom: height)),
            child: NoteEditorScreen(noteId: noteId, justCreated: justCreated),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The height of the screen the test is rendering into.
  double screenHeight(WidgetTester tester) =>
      tester.view.physicalSize.height / tester.view.devicePixelRatio;

  /// Where the caret is in the note's body, or null when nothing is focused.
  Selection? caretIn(WidgetTester tester) {
    final editor = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
    return editor.editorState.selection;
  }

  group('where a note opens', () {
    testWithHarness('a note created for this screen opens in its body', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id, justCreated: true);

      check(
        caretIn(tester),
      ).equals(Selection.single(path: [0], startOffset: 0));
      check(tester.testTextInput.isVisible).isTrue();
    });

    testWithHarness('an existing note opens as something to read', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      check(caretIn(tester)).isNull();
      check(tester.testTextInput.isVisible).isFalse();
    });

    testWithHarness('a note frozen by sync focuses nothing, however opened', (
      tester,
      harness,
    ) async {
      // There is nothing to type into, so the note it was created for is
      // beside the point.
      final note = await harness.noteService.createNote();
      await quarantineTheNote(harness, note.id);

      await openEditor(tester, harness, note.id, justCreated: true);

      check(caretIn(tester)).isNull();
      check(tester.testTextInput.isVisible).isFalse();
    });

    testWithHarness('the title is never what opens focused', (
      tester,
      harness,
    ) async {
      // Focusing the title would raise the keyboard too and look right,
      // while putting the first thing typed in the wrong field.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id, justCreated: true);

      final title = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Title'),
      );
      check(title.autofocus).isFalse();
      check(
        caretIn(tester),
      ).equals(Selection.single(path: [0], startOffset: 0));
    });
  });

  group('what an empty body says', () {
    /// The body's own state, which is what a test types into.
    EditorState bodyOf(WidgetTester tester) =>
        tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

    /// The placeholder is a bare `RichText` behind the document rather than
    /// a `Text`, so `findRichText` is what makes it findable at all.
    Finder theHint() => find.text('Note', findRichText: true);

    testWithHarness('a new note offers Note before anything is typed', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id, justCreated: true);

      check(theHint().evaluate()).isNotEmpty();
    });

    testWithHarness('and offers it on a note opened only to be read', (
      tester,
      harness,
    ) async {
      // Keep's hint belongs to the field, not to the caret: an empty note
      // says what it is whether or not it is focused.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      check(caretIn(tester)).isNull();
      check(theHint().evaluate()).isNotEmpty();
    });

    testWithHarness('the first character takes it away', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id, justCreated: true);

      final body = bodyOf(tester);
      final transaction = body.transaction
        ..insertText(body.getNodeAtPath([0])!, 0, 'a');
      await body.apply(transaction);
      await tester.pumpAndSettle();

      check(theHint().evaluate()).isEmpty();
    });

    testWithHarness('and it is never part of the note', (
      tester,
      harness,
    ) async {
      // The one assertion that proves the placeholder is presentation: it
      // reaches neither the document the card previews nor the row a
      // snapshot is built from.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id, justCreated: true);

      check(notePreviewOf(bodyOf(tester).document).plainText).isEmpty();
      final storedJson = await harness.noteService.loadDocumentJson(note.id);
      if (storedJson != null) {
        check(storedJson).not((it) => it.contains('Note'));
      }
    });
  });

  group('the title wraps, and its key moves on to the body', () {
    /// A note whose body already holds [lines], one paragraph each.
    Future<Note> aNoteWhoseBodySays(
      TestHarness harness,
      List<String> lines,
    ) async {
      final note = await harness.noteService.createNote();
      final document = Document.blank();
      for (var line = 0; line < lines.length; line++) {
        document.insert([line], [paragraphNode(text: lines[line])]);
      }
      await harness.noteService.recordTransaction(
        noteId: note.id,
        documentJson: document.toJson(),
      );
      return note;
    }

    Finder theTitle() => find.byType(TextField).first;

    /// The scroll view the whole note is rendered in, header included.
    ScrollPosition theNotesScroll(WidgetTester tester) {
      final editor = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
      return editor.editorState.scrollableState!.position;
    }

    /// Presses the key the soft keyboard offers on the focused field.
    Future<void> pressTheActionKey(WidgetTester tester) async {
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
    }

    testWithHarness('a long title wraps rather than scrolling sideways', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      final oneLine = tester.getSize(theTitle()).height;

      await tester.enterText(
        theTitle(),
        'A title long enough that no phone made could hold it on one line',
      );
      await tester.pumpAndSettle();

      check(tester.getSize(theTitle()).height).isGreaterThan(oneLine);
    });

    testWithHarness('and the field offers a next key, not a done key', (
      tester,
      harness,
    ) async {
      // The three that decide which key the IME draws. `maxLines` alone
      // would make the keyboard type `multiline`, and a multiline type is
      // what turns the action into a newline.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      final title = tester.widget<TextField>(theTitle());
      check(title.maxLines).isNull();
      check(title.keyboardType).equals(TextInputType.text);
      check(title.textInputAction).equals(TextInputAction.next);
    });

    testWithHarness('a one-line title is exactly its own line box tall', (
      tester,
      harness,
    ) async {
      // An ordinary `InputDecoration` floors its container at
      // `kMinInteractiveDimension`, so a one-line title stood 48dp tall
      // whatever its text measured -- a form field's figure, in a note.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await tester.enterText(theTitle(), 'Groceries');
      await tester.pumpAndSettle();

      final style = tester.widget<TextField>(theTitle()).style!;
      check(tester.getSize(theTitle()).height) //
          .equals(style.fontSize! * style.height!);
      check(tester.getSize(theTitle()).height).isLessThan(48);
    });

    testWithHarness('an empty title still reads its hint', (
      tester,
      harness,
    ) async {
      // Collapsing the decoration is what drops the floor, and the hint is
      // the one thing it must not drop with it.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      check(find.text('Title').evaluate()).isNotEmpty();
      final hint = tester.widget<Text>(find.text('Title'));
      check(hint.style?.fontSize ?? 0) //
          .equals(tester.widget<TextField>(theTitle()).style!.fontSize!);
    });

    testWithHarness('a title that wraps stands at the note\'s own pitch', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await tester.enterText(theTitle(), 'Groceries');
      await tester.pumpAndSettle();
      final oneLine = tester.getSize(theTitle()).height;

      await tester.enterText(
        theTitle(),
        'A title long enough that no phone made could hold it on one line',
      );
      await tester.pumpAndSettle();

      final lines = (tester.getSize(theTitle()).height / oneLine).round();
      check(lines, because: 'the title has to wrap').isGreaterThan(1);
      check(tester.getSize(theTitle()).height).equals(oneLine * lines);
    });

    testWithHarness('the title and the body show one caret, not two', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      final title = tester.widget<TextField>(theTitle());
      final body = tester
          .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
          .editorStyle;
      check(title.cursorColor).equals(body.cursorColor);
      check(title.cursorWidth).equals(body.cursorWidth);
      check(title.cursorColor).isNotNull().not(
        (it) =>
            it.equals(Theme.of(tester.element(theTitle())).colorScheme.primary),
      );
    });

    testWithHarness('pressing it lands the caret after the body\'s text', (
      tester,
      harness,
    ) async {
      final note = await aNoteWhoseBodySays(harness, ['first', 'second']);
      await openEditor(tester, harness, note.id);
      await tester.enterText(theTitle(), 'Groceries');
      await tester.pumpAndSettle();

      await pressTheActionKey(tester);

      // Behind what is already there: handing off to the start would put
      // the next thing typed in front of the note.
      check(
        caretIn(tester),
      ).equals(Selection.collapsed(Position(path: [1], offset: 6)));
    });

    testWithHarness('and on an empty body, at its only position', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await tester.enterText(theTitle(), 'Groceries');
      await tester.pumpAndSettle();

      await pressTheActionKey(tester);

      check(
        caretIn(tester),
      ).equals(Selection.collapsed(Position(path: [0], offset: 0)));
    });

    testWithHarness('and the note is scrolled to its bottom', (
      tester,
      harness,
    ) async {
      // Placing a caret is not showing it: nothing here reveals a selection
      // it did not place from a gesture, so without this the caret lands
      // below the fold with the keyboard over it.
      final lines = List.generate(60, (line) => 'line $line');
      final note = await aNoteWhoseBodySays(harness, lines);
      await openEditor(tester, harness, note.id);
      await tester.enterText(theTitle(), 'Groceries');
      await tester.pumpAndSettle();
      check(theNotesScroll(tester).pixels).equals(0);

      await pressTheActionKey(tester);

      final scroll = theNotesScroll(tester);
      check(scroll.pixels).equals(scroll.maxScrollExtent);
    });

    testWithHarness('while a note that fits does not move at all', (
      tester,
      harness,
    ) async {
      final note = await aNoteWhoseBodySays(harness, ['first', 'second']);
      await openEditor(tester, harness, note.id);
      await tester.enterText(theTitle(), 'Groceries');
      await tester.pumpAndSettle();

      await pressTheActionKey(tester);

      check(theNotesScroll(tester).pixels).equals(0);
    });

    testWithHarness('the handoff places a selection and writes nothing', (
      tester,
      harness,
    ) async {
      // What `F006` rests on: a new note nobody typed into is still empty
      // afterwards, so backing out of it still discards it. A transaction
      // here would be a stored document, a queued snapshot and a sync.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id, justCreated: true);

      await pressTheActionKey(tester);

      check(await harness.noteService.loadDocumentJson(note.id)).isNull();
      check(find.byTooltip('Undo').evaluate()).isEmpty();
    });

    testWithHarness('a note that refuses edits stays where it is', (
      tester,
      harness,
    ) async {
      // Called directly rather than through the IME: a read-only field
      // opens no input connection on this host, and the callback is
      // supplied on such a note precisely so that Flutter's own default —
      // a walk of the focus tree — is not what runs instead.
      final note = await aNoteWhoseBodySays(harness, ['first', 'second']);
      await quarantineTheNote(harness, note.id);
      await openEditor(tester, harness, note.id);

      tester.widget<TextField>(theTitle()).onEditingComplete!();
      await tester.pumpAndSettle();

      check(tester.widget<TextField>(theTitle()).readOnly).isTrue();
      check(caretIn(tester)).isNull();
    });

    testWithHarness('a line break already in the title survives untouched', (
      tester,
      harness,
    ) async {
      // A newline cannot be typed into the title — the action key moves on
      // instead — but one can arrive by paste, by import or by sync, and
      // the field renders it rather than rewriting it to a space.
      final note = await harness.noteService.createNote();
      await harness.noteService.updateTitle(note.id, 'Two\nlines');

      await openEditor(tester, harness, note.id);

      check(
        tester.widget<TextField>(theTitle()).controller!.text,
      ).equals('Two\nlines');
      final stored = await harness.noteService.getNote(note.id);
      check(
        stored,
      ).isNotNull().has((n) => n.title, 'title').equals('Two\nlines');
    });
  });

  testWithHarness('tapping the body asks for the keyboard again', (
    tester,
    harness,
  ) async {
    // On this host it holds through AppFlowy's desktop selection service
    // either way, which already closes the connection on tap-down. The test
    // records the contract; `raise_keyboard_on_tap_test.dart` is what catches
    // a regression in the part this repo owns.
    final note = await harness.noteService.createNote();
    await openEditor(tester, harness, note.id);

    await tester.tap(find.byType(AppFlowyEditor));
    await tester.pumpAndSettle();
    // What dismissing the keyboard on Android does: it hides the IME without
    // closing the connection and without telling the app.
    tester.testTextInput.hide();
    await tester.tap(find.byType(AppFlowyEditor));
    await tester.pumpAndSettle();

    check(tester.testTextInput.isVisible).isTrue();
  });

  testWithHarness(
    'a note with a version this device could not read is read-only',
    (tester, harness) async {
      final note = await harness.noteService.createNote();
      await quarantineTheNote(harness, note.id);

      await openEditor(tester, harness, note.id);

      final title = tester.widget<TextField>(find.byType(TextField).first);
      final editor = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
      check(title.readOnly).isTrue();
      check(editor.editable).isFalse();
    },
  );

  testWithHarness('and says why, and whose version is on screen', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await quarantineTheNote(harness, note.id);

    await openEditor(tester, harness, note.id);

    check(find.textContaining('does not have the key').evaluate()).isNotEmpty();
    check(
      find
          .text(
            "You are seeing this device's own last version of this "
            'note.',
          )
          .evaluate(),
    ).isNotEmpty();
  });

  testWithHarness('pin and archive refuse the edit on a read-only note', (
    tester,
    harness,
  ) async {
    // Every one of them assembles the same snapshot, so a pin that quietly
    // queued a row the gate holds would make "read-only" a lie.
    final note = await harness.noteService.createNote();
    await quarantineTheNote(harness, note.id);

    await openEditor(tester, harness, note.id);
    await tester.tap(find.byIcon(Icons.push_pin_outlined));
    await tester.tap(find.byIcon(Icons.archive_outlined));
    await tester.pumpAndSettle();

    final unchanged = await harness.noteService.getNote(note.id);
    check(unchanged).isNotNull()
      ..has((n) => n.pinned, 'pinned').isFalse()
      ..has((n) => n.archived, 'archived').isFalse();
  });

  testWithHarness('a note this build may not write is read-only as well', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.needsANewerWriter);

    await openEditor(tester, harness, note.id);

    final title = tester.widget<TextField>(find.byType(TextField).first);
    check(title.readOnly).isTrue();
    check(
      find.textContaining('written by a newer version of the app').evaluate(),
    ).isNotEmpty();
  });

  testWithHarness('a frozen note\'s disabled controls stay silent', (
    tester,
    harness,
  ) async {
    // The strip above the note already says why, and offers no way out to
    // follow — unlike the trash, there is no `Restore` for "wait for sync",
    // so a notice would repeat the strip and end in a dead end.
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.needsANewerWriter);

    await openEditor(tester, harness, note.id);
    await tester.tap(find.byTooltip('Pin'));
    await tester.tap(find.byTooltip('Formatting'));
    await tester.pumpAndSettle();

    check(find.text('Notes in Trash cannot be edited.').evaluate()).isEmpty();
    check(
      await harness.noteService.getNote(note.id),
    ).isNotNull().has((n) => n.pinned, 'pinned').isFalse();
  });

  testWithHarness(
    'and a frozen note raises no keyboard either',
    (tester, harness) async {
      final note = await harness.noteService.createNote();
      await holdTheNotesRow(harness, note.id, OutboxHold.needsANewerWriter);

      await openEditor(tester, harness, note.id);

      final editor = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
      check(editor.disableKeyboardService).isTrue();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWithHarness('a note whose own editor holds a version stays writable', (
    tester,
    harness,
  ) async {
    // That hold is this screen's own and clears when it closes, so making
    // the note read-only would lock the user out of what they are typing
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByOwningDomain);

    await openEditor(tester, harness, note.id);

    final title = tester.widget<TextField>(find.byType(TextField).first);
    check(title.readOnly).isFalse();
    check(
      find
          .text('This change goes out when you finish editing this note.')
          .evaluate(),
    ).isNotEmpty();
  });

  testWithHarness('an undelivered edit is reported on a frozen note too', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByQuarantine);
    await quarantineTheNote(harness, note.id);

    await openEditor(tester, harness, note.id);

    check(
      find.text('Your last change to it is waiting to be sent.').evaluate(),
    ).isNotEmpty();
  });

  testWithHarness('a note with nothing outstanding says nothing at all', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();

    await openEditor(tester, harness, note.id);

    check(
      find.textContaining('last version of this note').evaluate(),
    ).isEmpty();
    // The title's is the only field the editor has: labels are attached by
    // typing `#` in the body or on the labels screen, so there is no
    // add-label box sitting there asking to be filled in.
    check(find.byType(TextField).evaluate()).length.equals(1);
  });

  testWithHarness('typing a title persists it through the service', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'My Title');
    await tester.pumpAndSettle();

    final updated = await harness.noteService.getNote(note.id);
    check(updated).isNotNull().has((n) => n.title, 'title').equals('My Title');
  });

  testWithHarness('tapping the pin action toggles the note', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.push_pin_outlined));
    await tester.pumpAndSettle();

    final updated = await harness.noteService.getNote(note.id);
    check(updated).isNotNull().has((n) => n.pinned, 'pinned').isTrue();
    check(find.byIcon(Icons.push_pin).evaluate()).isNotEmpty();
  });

  /// The `Material` a control paints its chrome with — the rendered surface
  /// rather than a `ButtonStyle` resolved by hand, since that is the widget
  /// `ButtonStyleButton.build` puts the fill and the shape on.
  Material chromeOf(WidgetTester tester, String tooltip) {
    final button = find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    );
    final surface = find.descendant(
      of: button,
      matching: find.byType(Material),
    );
    return tester.widget<Material>(surface.first);
  }

  /// Where a control's chrome actually lands, which is the 40dp fill rather
  /// than the 48dp box around it.
  Rect fillRectOf(WidgetTester tester, String tooltip) {
    final button = find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    );
    return tester.getRect(
      find.descendant(of: button, matching: find.byType(Material)).first,
    );
  }

  testWithHarness('the app bar\'s actions are rounded, not round', (
    tester,
    harness,
  ) async {
    // One test for both shapes, because the point is the contrast between
    // them: where a control sits is what says which of the two it is, the
    // same way it says whether a fill marks a hit area or reports a state.
    final note = await harness.noteService.createNote();

    await openEditor(tester, harness, note.id);

    check(chromeOf(tester, 'Pin').shape).isA<RoundedRectangleBorder>();
    check(chromeOf(tester, 'Archive').shape).isA<RoundedRectangleBorder>();
    check(chromeOf(tester, 'More').shape).isA<CircleBorder>();
  });

  testWithHarness('and pinning the note does not change their fill', (
    tester,
    harness,
  ) async {
    // Pin and archive are toggles, and this screen makes a filled rounded
    // rectangle mean "on" in the formatting row — but their glyph already
    // flips and the tooltip flips with it, so a third signal would only put
    // the app's accent in the app bar (`F048`).
    final note = await harness.noteService.createNote();

    await openEditor(tester, harness, note.id);
    final unpinned = chromeOf(tester, 'Pin').color;
    await tester.tap(find.byIcon(Icons.push_pin_outlined));
    await tester.pumpAndSettle();

    check(find.byTooltip('Unpin').evaluate()).isNotEmpty();
    check(chromeOf(tester, 'Unpin').color).equals(unpinned);
  });

  testWithHarness('a coloured note colours every control on the screen', (
    tester,
    harness,
  ) async {
    // Nine grey pills on a green note is the app's own colour showing
    // through the note's. Both ends of the screen are checked at once
    // because they are one decision: `AppTheme.controlSurface` is the rung
    // `NotePalette` already argued for, moved off the bars and onto the
    // controls (`B025`).
    final colours = AppTheme.light().colorScheme;
    final coral = NotePalette.swatches.first;
    final note = await harness.noteService.createNote();
    await harness.noteService.setColour(note.id, coral.value);

    await openEditor(tester, harness, note.id);

    final expected = NotePalette.controlSurfaceOf(coral.light, colours);
    for (final control in ['Pin', 'Archive', 'Add', 'Colour', 'More']) {
      check(chromeOf(tester, control).color, because: control).equals(expected);
    }
    check(expected).not((c) => c.equals(colours.surfaceContainerHighest));
  });

  testWithHarness('the app bar keeps pin and archive, and nothing else', (
    tester,
    harness,
  ) async {
    // Undo, redo and labels moved into the bottom bar and its more sheet, so
    // the screen has one control per action rather than two.
    final note = await harness.noteService.createNote();

    await openEditor(tester, harness, note.id);

    final actions = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(IconButton),
    );
    check(actions.evaluate()).length.equals(2);
    check(find.byIcon(Icons.label_outline).evaluate()).isEmpty();
    check(find.byType(EditorBottomBar).evaluate()).isNotEmpty();

    // The case that made the count interesting: the checkbox menu used to be
    // the third action here, and it is the one control on the bar that was
    // about the note's content rather than about the note as a record.
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Checkboxes'));
    await tester.pumpAndSettle();

    check(find.byTooltip('Checkbox options').evaluate()).isNotEmpty();
    check(actions.evaluate()).length.equals(2);
  });

  testWithHarness('and its trailing action ends on the note\'s own ruler', (
    tester,
    harness,
  ) async {
    // Three rulers down one screen, and they have to be one line. The body
    // is inset 16 and the strip pays the same by another route — 12, plus
    // the 4 an M3 `IconButton` leaves between its 48dp box and its 40dp
    // fill. `AppBar.actionsPadding` defaults to `EdgeInsets.zero`, which
    // left the archive button's fill 4dp short of the screen edge and
    // 12 past the line everything else stops on.
    final note = await harness.noteService.createNote();

    await openEditor(tester, harness, note.id);

    final archive = fillRectOf(tester, 'Archive');
    check(
      archive.right,
    ).equals(tester.getRect(find.byType(AppFlowyEditor)).right);
    check(archive.right).equals(fillRectOf(tester, 'More').right);
  });

  group('the title carries the controls that act on it', () {
    Finder theTitle() => find.byType(TextField).first;

    /// The line box the title is laid out in, which is what each of its two
    /// controls is centred on.
    double lineBoxOf(WidgetTester tester) {
      final style = tester.widget<TextField>(theTitle()).style!;
      return style.fontSize! * style.height!;
    }

    Future<void> showTheCheckboxes(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Checkboxes'));
      await tester.pumpAndSettle();
    }

    /// Puts the caret in the title and types [title] into it.
    Future<void> typeATitle(WidgetTester tester, String title) async {
      await tester.tap(theTitle());
      await tester.pumpAndSettle();
      await tester.enterText(theTitle(), title);
      await tester.pumpAndSettle();
    }

    IconButton buttonOf(WidgetTester tester, String tooltip) =>
        tester.widget<IconButton>(
          find.ancestor(
            of: find.byTooltip(tooltip),
            matching: find.byType(IconButton),
          ),
        );

    testWithHarness('the checkbox menu stands at the title, not on the bar', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);

      await showTheCheckboxes(tester);

      check(
        find
            .descendant(
              of: find.byType(AppBar),
              matching: find.byTooltip('Checkbox options'),
            )
            .evaluate(),
      ).isEmpty();
      final title = tester.getRect(theTitle());
      final menu = fillRectOf(tester, 'Checkbox options');
      // On the title's first line box, and ending on the ruler the note's
      // own text ends on -- the one the app bar's trailing action ends on.
      check(menu.center.dy).equals(title.top + lineBoxOf(tester) / 2);
      check(menu.right).equals(title.right);
    });

    testWithHarness('and it is a bare glyph, at the note\'s own strength', (
      tester,
      harness,
    ) async {
      // It sits on the note with nothing under it, so a fill would be a slab
      // on the title and M3's own foreground would draw it a step below the
      // words beside it.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);

      await showTheCheckboxes(tester);

      check(chromeOf(tester, 'Checkbox options').color) //
          .equals(Colors.transparent);
      final glyph = find.descendant(
        of: find.byTooltip('Checkbox options'),
        matching: find.byIcon(Icons.more_vert),
      );
      check(glyph.evaluate()).isNotEmpty();
      final colours = Theme.of(tester.element(theTitle())).colorScheme;
      check(
        IconTheme.of(tester.element(glyph.first)).color,
      ).equals(colours.onSurface);
    });

    testWithHarness('the title shows no clear button until it has a caret', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.updateTitle(note.id, 'Groceries');
      await openEditor(tester, harness, note.id);

      check(find.byTooltip('Clear title').evaluate()).isEmpty();

      await tester.tap(theTitle());
      await tester.pumpAndSettle();

      check(find.byTooltip('Clear title').evaluate()).isNotEmpty();
    });

    testWithHarness('and none once the body takes the caret back', (
      tester,
      harness,
    ) async {
      // The caret is placed on the editor's own state rather than by tapping
      // the body: a tap moves Flutter's focus in a widget test and does not
      // on a device, which is what hid this. It is also how
      // `_addAChecklistLine` puts a caret back, which is the screen's own
      // route into the body.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await typeATitle(tester, 'Groceries');
      check(find.byTooltip('Clear title').evaluate()).isNotEmpty();

      tester
          .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
          .editorState
          .selection = Selection.collapsed(
        Position(path: [0]),
      );
      await tester.pumpAndSettle();

      check(find.byTooltip('Clear title').evaluate()).isEmpty();
      check(
        tester.widget<TextField>(theTitle()).focusNode!.hasFocus,
        because: 'the body holds the caret, so the title holds no focus',
      ).isFalse();
    });

    testWithHarness('and none at all while the title is empty', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);

      await tester.tap(theTitle());
      await tester.pumpAndSettle();

      check(find.byTooltip('Clear title').evaluate()).isEmpty();

      await tester.enterText(theTitle(), 'G');
      await tester.pumpAndSettle();

      check(find.byTooltip('Clear title').evaluate()).isNotEmpty();
    });

    testWithHarness('clearing empties the title and records the edit', (
      tester,
      harness,
    ) async {
      // `controller.clear()` never reaches `onChanged` -- `EditableText`
      // fires that from the IME's own path -- so a button that only wrote
      // the field would leave the old title on the record.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await typeATitle(tester, 'Groceries');
      check(
        await harness.noteService.getNote(note.id),
      ).isNotNull().has((n) => n.title, 'title').equals('Groceries');

      await tester.tap(find.byTooltip('Clear title'));
      await tester.pumpAndSettle();

      check(tester.widget<TextField>(theTitle()).controller!.text).isEmpty();
      check(
        await harness.noteService.getNote(note.id),
      ).isNotNull().has((n) => n.title, 'title').isEmpty();
      // And the caret stayed where it was: an `InkWell` does not take focus
      // on tap, which is what makes a focus-gated control tappable at all.
      check(tester.widget<TextField>(theTitle()).focusNode!.hasFocus).isTrue();
      check(find.byTooltip('Clear title').evaluate()).isEmpty();
    });

    testWithHarness('and a press with a mouse keeps the caret too', (
      tester,
      harness,
    ) async {
      // Every desktop platform, and every mouse anywhere, drops a field's
      // focus on a pointer-down outside it -- and "outside" is decided by
      // tap region rather than by what is drawn over the field. Without a
      // `TextFieldTapRegion` the button rebuilds away under the pointer and
      // the press never lands at all.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await typeATitle(tester, 'Groceries');

      await tester.tap(
        find.byTooltip('Clear title'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();

      check(tester.widget<TextField>(theTitle()).controller!.text).isEmpty();
      check(tester.widget<TextField>(theTitle()).focusNode!.hasFocus).isTrue();
    });

    testWithHarness('a wrapped title takes the menu on its first line box', (
      tester,
      harness,
    ) async {
      // Neither control is placed from the field's height: the title wraps
      // to any number of lines, so the menu takes the first line box and the
      // clear button the last, whatever it measures.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await showTheCheckboxes(tester);
      await typeATitle(
        tester,
        'A title long enough that no phone made could hold it on one line, '
        'nor on two of them, nor even on most of a third',
      );

      final title = tester.getRect(theTitle());
      final lineBox = lineBoxOf(tester);
      check((title.height / lineBox).round()).isGreaterOrEqual(3);
      final menu = fillRectOf(tester, 'Checkbox options');
      final clear = fillRectOf(tester, 'Clear title');
      check(menu.center.dy).equals(title.top + lineBox / 2);
      check(clear.center.dy).equals(title.bottom - lineBox / 2);
      check(menu.overlaps(clear)).isFalse();
    });

    testWithHarness('and the clear button steps in while the menu is there', (
      tester,
      harness,
    ) async {
      // The case the step-in exists for: on a one-line title both controls
      // want the same line box as well as the same edge.
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await typeATitle(tester, 'Groceries');
      final ruler = tester.getRect(theTitle()).right;
      check(fillRectOf(tester, 'Clear title').right).equals(ruler);

      await showTheCheckboxes(tester);

      final menu = fillRectOf(tester, 'Checkbox options');
      final clear = fillRectOf(tester, 'Clear title');
      check(menu.right).equals(ruler);
      check(clear.right).isLessThan(menu.left);
      check(menu.overlaps(clear)).isFalse();
    });

    testWithHarness('and steps back out again when it leaves', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await typeATitle(tester, 'Groceries');
      final ruler = tester.getRect(theTitle()).right;
      await showTheCheckboxes(tester);

      await tester.tap(find.byTooltip('Checkbox options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide checkboxes'));
      await tester.pumpAndSettle();

      check(find.byTooltip('Checkbox options').evaluate()).isEmpty();
      check(fillRectOf(tester, 'Clear title').right).equals(ruler);
    });

    testWithHarness('the clear button wears the note\'s own colour', (
      tester,
      harness,
    ) async {
      // It is drawn over live text, so its fill is what keeps the glyph and
      // the letters under it apart -- and on a coloured note that fill is
      // the note's own step, like every other pill on the screen (`B025`).
      final colours = AppTheme.light().colorScheme;
      final coral = NotePalette.swatches.first;
      final note = await harness.noteService.createNote();
      await harness.noteService.setColour(note.id, coral.value);
      await openEditor(tester, harness, note.id);

      await typeATitle(tester, 'Groceries');

      check(chromeOf(tester, 'Clear title').color) //
          .equals(NotePalette.controlSurfaceOf(coral.light, colours));
      check(chromeOf(tester, 'Clear title').shape) //
          .isA<RoundedRectangleBorder>();
    });

    testWithHarness('in the trash both controls refuse, and say why', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);
      await typeATitle(tester, 'Groceries');
      await harness.noteService.trash(note.id);
      await tester.pumpAndSettle();

      check(buttonOf(tester, 'Clear title').onPressed).isNull();
      await tester.tap(find.byTooltip('Clear title'));
      await tester.pumpAndSettle();

      check(
        find.text('Notes in Trash cannot be edited.').evaluate(),
      ).isNotEmpty();
      check(
        tester.widget<TextField>(theTitle()).controller!.text,
      ).equals('Groceries');
    });
  });

  group('each bar\'s surface follows the note\'s scroll', () {
    final colours = AppTheme.light().colorScheme;

    /// A note of [lines] paragraphs, which is how a note is made to run past
    /// the bottom of the screen.
    Future<Note> aLongNote(TestHarness harness, {required int lines}) async {
      final note = await harness.noteService.createNote();
      final document = Document.blank();
      for (var line = 0; line < lines; line++) {
        document.insert([line], [paragraphNode(text: 'line $line')]);
      }
      await harness.noteService.recordTransaction(
        noteId: note.id,
        documentJson: document.toJson(),
      );
      return note;
    }

    /// The colour the strip is painting behind whichever row is in it.
    ///
    /// Read off the widget that paints it rather than off either row: the
    /// surface belongs to the strip, and the two rows swap in and out of it.
    Color? stripSurfaceOf(WidgetTester tester) {
      final painted = find.ancestor(
        of: find.byType(EditorBottomBar),
        matching: find.byType(AnimatedContainer),
      );
      final container = tester.widget<AnimatedContainer>(painted.first);
      return (container.decoration as BoxDecoration?)?.color;
    }

    /// The colour the app bar actually puts on screen.
    ///
    /// Not `Material.color`, which is only what it was handed: `Material`
    /// blends `surfaceTintColor` in at its own elevation before painting, so
    /// a bar can carry the right colour role and still paint a different
    /// colour from the strip wearing the same one. That is what it did, and
    /// reading the role alone is what let it.
    Color? appBarSurfaceOf(WidgetTester tester) {
      final painted = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(Material),
      );
      final material = tester.widget<Material>(painted.first);
      final colour = material.color;
      if (colour == null) return null;
      return ElevationOverlay.applySurfaceTint(
        colour,
        material.surfaceTintColor,
        material.elevation,
      );
    }

    testWithHarness('a note that fits leaves both bars bare', (
      tester,
      harness,
    ) async {
      // A bar that paints a surface here would draw a band separating
      // nothing from nothing, which is what makes one note look like three
      // stacked panels.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      check(stripSurfaceOf(tester)).equals(colours.surface);
      check(appBarSurfaceOf(tester)).equals(colours.surface);
    });

    testWithHarness('and the strip paints one while the note runs below it', (
      tester,
      harness,
    ) async {
      // The half Material does not give away: `AppBar` resolves
      // `scrolledUnder` for itself and there is no equivalent for a bar at
      // the other end of the same scroll view.
      final note = await aLongNote(harness, lines: 60);

      await openEditor(tester, harness, note.id);

      check(stripSurfaceOf(tester)).equals(AppTheme.barSurface(colours));
    });

    testWithHarness('while the app bar, at the top of it, still paints none', (
      tester,
      harness,
    ) async {
      // The two ends are one rule read from opposite sides, so on a long
      // note at the top exactly one of them is painted.
      final note = await aLongNote(harness, lines: 60);

      await openEditor(tester, harness, note.id);

      check(appBarSurfaceOf(tester)).equals(colours.surface);
    });

    testWithHarness('and when it does paint, it paints the strip\'s colour', (
      tester,
      harness,
    ) async {
      // One role between them is not enough on its own. `AppBar` raises
      // itself to elevation 3 under a scroll, and `Material` blends the
      // surface tint in at that elevation, so the same role painted two
      // colours until the elevation was taken away.
      final note = await aLongNote(harness, lines: 60);
      await openEditor(tester, harness, note.id);

      await tester.drag(find.byType(AppFlowyEditor), const Offset(0, -400));
      await tester.pumpAndSettle();

      check(appBarSurfaceOf(tester)).equals(AppTheme.barSurface(colours));
    });

    testWithHarness('the note carries a scrollbar of its own', (
      tester,
      harness,
    ) async {
      // The editor's scroll view is a `ScrollablePositionedList` that keeps
      // its controller to itself, so this reads the metrics off the
      // notifications instead — which is worth a test, because getting it
      // wrong shows up as no scrollbar at all rather than as an error.
      final note = await aLongNote(harness, lines: 60);

      await openEditor(tester, harness, note.id);

      final scrollbar = find.ancestor(
        of: find.byType(AppFlowyEditor),
        matching: find.byType(Scrollbar),
      );
      check(scrollbar.evaluate()).isNotEmpty();
    });

    /// The colour the screen behind the note paints.
    ///
    /// The `Scaffold`'s own background `Material`, which is the first one
    /// under it -- read rather than taken off the widget, for the reason
    /// [appBarSurfaceOf] gives.
    Color? bodySurfaceOf(WidgetTester tester) {
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(Scaffold),
              matching: find.byType(Material),
            )
            .first,
      );
      final colour = material.color;
      if (colour == null) return null;
      return ElevationOverlay.applySurfaceTint(
        colour,
        material.surfaceTintColor,
        material.elevation,
      );
    }

    /// [note] wearing Coral, which is the first of Keep's eleven.
    Future<NoteSwatch> colour(TestHarness harness, String noteId) async {
      final coral = NotePalette.swatches.first;
      await harness.noteService.setColour(noteId, coral.value);
      return coral;
    }

    testWithHarness('a coloured note is worn by the whole screen', (
      tester,
      harness,
    ) async {
      // Keep colours the screen, not a panel between two grey bars. Both
      // bars paint nothing of their own, so what shows through them is the
      // `Scaffold` behind — which is why both halves are checked together: a
      // bar painting nothing over a screen painting nothing is a black band,
      // and either check alone would pass for it.
      final note = await harness.noteService.createNote();
      final coral = await colour(harness, note.id);

      await openEditor(tester, harness, note.id);

      check(bodySurfaceOf(tester)).equals(coral.light);
      check(appBarSurfaceOf(tester)).equals(Colors.transparent);
      check(stripSurfaceOf(tester)).equals(Colors.transparent);
    });

    testWithHarness('and neither bar steps off it while the note runs under', (
      tester,
      harness,
    ) async {
      // `F048` and `F056` gave both bars a step off the note's colour, and
      // `B025` takes it back: there is room over a swatch for one rung, the
      // controls spend it now, and Keep's own bars wear the note flat so
      // that a background image can show through them (`B025`).
      final note = await aLongNote(harness, lines: 60);
      final coral = await colour(harness, note.id);

      await openEditor(tester, harness, note.id);

      check(stripSurfaceOf(tester)).equals(Colors.transparent);
      check(appBarSurfaceOf(tester)).equals(Colors.transparent);
      check(bodySurfaceOf(tester)).equals(coral.light);
    });

    testWithHarness('nor once the note has been scrolled under the app bar', (
      tester,
      harness,
    ) async {
      // The other scroll state, at the other end. On an uncoloured note this
      // is where the band appears; on a coloured one there is none to appear.
      final note = await aLongNote(harness, lines: 60);
      final coral = await colour(harness, note.id);
      await openEditor(tester, harness, note.id);

      await tester.drag(find.byType(AppFlowyEditor), const Offset(0, -400));
      await tester.pumpAndSettle();

      check(appBarSurfaceOf(tester)).equals(Colors.transparent);
      check(stripSurfaceOf(tester)).equals(Colors.transparent);
      check(bodySurfaceOf(tester)).equals(coral.light);
    });

    testWithHarness('a colour the build cannot read leaves the screen bare', (
      tester,
      harness,
    ) async {
      // The note keeps the value and the screen simply has nothing to paint
      // with it. Nothing throws, and the editor still opens.
      final note = await harness.noteService.createNote();
      await harness.noteService.setColour(note.id, 'rgb(250 175 168)');

      await openEditor(tester, harness, note.id);

      check(bodySurfaceOf(tester)).equals(colours.surface);
      check(appBarSurfaceOf(tester)).equals(colours.surface);
      check(stripSurfaceOf(tester)).equals(colours.surface);
    });
  });

  group('the note\'s labels, under its body', () {
    /// A note carrying one label called [name], with [body] as its text.
    Future<Note> aLabelledNote(
      TestHarness harness, {
      required String name,
      required String body,
    }) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.recordTransaction(
        noteId: note.id,
        documentJson:
            (Document.blank()..insert([0], [paragraphNode(text: body)]))
                .toJson(),
      );
      final labelId = await harness.labelService.create(name);
      await harness.noteService.addLabel(noteId: note.id, labelId: labelId!);
      return note;
    }

    testWithHarness('they scroll with the note, below its text', (
      tester,
      harness,
    ) async {
      // Inside the editor's own scroll container, which is what puts them
      // under the body rather than pinned somewhere around it.
      final note = await aLabelledNote(harness, name: 'work', body: 'hello');

      await openEditor(tester, harness, note.id);

      final editor = find.byType(AppFlowyEditor);
      final chips = find.byType(NoteLabelChips);
      check(
        find.descendant(of: editor, matching: chips).evaluate(),
      ).isNotEmpty();

      // Against the paragraph's own component rather than its text: the
      // body is AppFlowy's rich text, not a `Text` widget `find.text`
      // would see.
      //
      // Against a chip rather than against the strip: the document's blocks
      // carry no padding of their own any more, so the strip's own top edge
      // now begins exactly where the last line ends and the gap under the
      // body is the strip's own `Padding`.
      final editorState = tester.widget<AppFlowyEditor>(editor).editorState;
      final paragraph = find.byKey(editorState.getNodeAtPath([0])!.key);
      check(
        tester.getTopLeft(find.byType(ActionChip).first).dy,
      ).isGreaterThan(tester.getBottomLeft(paragraph).dy);
    });

    testWithHarness('tapping one opens the screen the more menu opens', (
      tester,
      harness,
    ) async {
      final note = await aLabelledNote(harness, name: 'work', body: 'hello');

      await openEditor(tester, harness, note.id);
      await tester.tap(find.widgetWithText(ActionChip, 'work'));
      await tester.pumpAndSettle();

      check(find.byType(LabelsScreen).evaluate()).isNotEmpty();
      check(find.text('Enter label name').evaluate()).isNotEmpty();

      await tester.pageBack();
      await tester.pumpAndSettle();
    });

    testWithHarness('a note this device may not write opens nothing', (
      tester,
      harness,
    ) async {
      // The screen a tap opens exists to change the labels, so offering it
      // on a frozen note would be a writing path read-only did not close.
      final note = await aLabelledNote(harness, name: 'work', body: 'hello');
      await quarantineTheNote(harness, note.id);

      await openEditor(tester, harness, note.id);
      await tester.tap(find.widgetWithText(ActionChip, 'work'));
      await tester.pumpAndSettle();

      check(find.byType(LabelsScreen).evaluate()).isEmpty();
    });

    testWithHarness('an unlabelled note shows no strip at all', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      check(find.byType(ActionChip).evaluate()).isEmpty();
    });
  });

  testWithHarness('the more sheet is titled from the note it was opened on', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();

    await openEditor(tester, harness, note.id);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    check(find.text('Edited just now').evaluate()).isNotEmpty();
  });

  group('delete, which is the one action that ends the screen', () {
    /// A note the list shows under [title].
    Future<Note> aNoteCalled(TestHarness harness, String title) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.updateTitle(note.id, title);
      return note;
    }

    /// Opens the note from the list the way the app does, and chooses delete
    /// from the more sheet.
    ///
    /// Driven from the list rather than from the editor alone, because half
    /// of what delete does is leave the note out of it.
    Future<void> chooseDeleteFromTheList(
      WidgetTester tester,
      TestHarness harness, {
      required String title,
    }) async {
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
    }

    /// The same, carried through the question the editor now asks.
    ///
    /// The confirmation is tapped only if one is up: on a note this device
    /// may not write the sheet's row is disabled and no dialog ever opens, so
    /// a helper that insisted on one would fail that test for the wrong
    /// reason. The finder is scoped to the dialog because the sheet row
    /// carries the same word.
    Future<void> deleteFromTheList(
      WidgetTester tester,
      TestHarness harness, {
      required String title,
    }) async {
      await chooseDeleteFromTheList(tester, harness, title: title);
      final confirm = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Delete'),
      );
      if (confirm.evaluate().isEmpty) return;
      await tester.tap(confirm);
      await tester.pumpAndSettle();
    }

    /// When the note was trashed, or null while it is a live note.
    Future<DateTime?> trashedAtOf(TestHarness harness, String noteId) async {
      final snapshot = await harness.noteService.snapshot(noteId);
      return snapshot?.trashedAt;
    }

    testWithHarness('trashes the note, pops the editor and leaves the list', (
      tester,
      harness,
    ) async {
      // Nothing in the list layer removes it: the query the list watches
      // excludes trashed notes, so the card goes on its own.
      final note = await aNoteCalled(harness, 'Groceries');

      await deleteFromTheList(tester, harness, title: 'Groceries');

      check(find.byType(NoteEditorScreen).evaluate()).isEmpty();
      check(find.byType(NoteCard).evaluate()).isEmpty();
      // Trashed rather than deleted: the stamp is what every device runs its
      // own retention window against
      // (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
      check(await trashedAtOf(harness, note.id)).isNotNull();
    });

    testWithHarness('and says so, offering to undo it', (
      tester,
      harness,
    ) async {
      final note = await aNoteCalled(harness, 'Groceries');

      await deleteFromTheList(tester, harness, title: 'Groceries');
      check(find.text('Note moved to trash').evaluate()).isNotEmpty();

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(await trashedAtOf(harness, note.id)).isNull();
      check(find.byType(NoteCard).evaluate()).isNotEmpty();
    });

    testWithHarness('asks before it trashes, naming the account\'s window', (
      tester,
      harness,
    ) async {
      final note = await aNoteCalled(harness, 'Groceries');

      await chooseDeleteFromTheList(tester, harness, title: 'Groceries');

      check(find.text('Delete note?').evaluate()).isNotEmpty();
      check(
        find
            .text(
              'This note will be moved to the trash and permanently '
              'deleted from all your devices after 7 days.',
            )
            .evaluate(),
      ).isNotEmpty();
      // Nothing has happened yet: the question is the whole of what the tap
      // did.
      check(await trashedAtOf(harness, note.id)).isNull();
    });

    testWithHarness('cancelling leaves the note alone and the editor open', (
      tester,
      harness,
    ) async {
      final note = await aNoteCalled(harness, 'Groceries');

      await chooseDeleteFromTheList(tester, harness, title: 'Groceries');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(await trashedAtOf(harness, note.id)).isNull();
      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
    });

    testWithHarness('dismissing the question is a no', (tester, harness) async {
      final note = await aNoteCalled(harness, 'Groceries');

      await chooseDeleteFromTheList(tester, harness, title: 'Groceries');
      // The barrier, which is everything outside the dialog.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      check(await trashedAtOf(harness, note.id)).isNull();
      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
    });

    testWithHarness('a longer window is the one the question names', (
      tester,
      harness,
    ) async {
      await aNoteCalled(harness, 'Groceries');
      await harness.settingsService.setTrashWindow(const Duration(days: 30));

      await chooseDeleteFromTheList(tester, harness, title: 'Groceries');

      check(
        find
            .text(
              'This note will be moved to the trash and permanently '
              'deleted from all your devices after 30 days.',
            )
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('names what the copies of the note lose with it', (
      tester,
      harness,
    ) async {
      // The original owns the shared past, so trashing it starts a clock on
      // versions the copy has no other way to reach
      // (`doc/adr/0027-fork-detection-and-resolution.md` §4).
      final original = await aNoteCalled(harness, 'Groceries');
      await harness.noteService.keepBoth(
        original.id,
        NoteSnapshot(
          rank: 'n',
          title: 'Groceries, my version',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          document: null,
        ),
        basedOn: 'change-1',
      );

      await chooseDeleteFromTheList(tester, harness, title: 'Groceries');

      check(
        find
            .textContaining(
              'This note holds the earlier versions of 1 other note that '
              'was split off it.',
            )
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('a note this device may not write cannot be deleted', (
      tester,
      harness,
    ) async {
      // Trashing queues the same snapshot a pin does, so it belongs to the
      // same refusal as the title, the body and the labels.
      final note = await aNoteCalled(harness, 'Groceries');
      await quarantineTheNote(harness, note.id);
      await harness.syncModule.refreshStatus();

      await deleteFromTheList(tester, harness, title: 'Groceries');

      check(await trashedAtOf(harness, note.id)).isNull();
      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
    });
  });

  group('a note that is one side of a conflict', () {
    /// A note the account already has, and the copy that forked off it.
    ///
    /// Read rather than watched: a widget test never awaits a drift stream
    /// (`frontend/doc/architecture/testing.md`).
    Future<({String originalId, String copyId})> aConflict(
      TestHarness harness,
    ) async {
      final now = DateTime.now();
      final original = await harness.noteService.createNote();
      await harness.noteService.updateTitle(original.id, 'as they have it');
      await harness.noteService.keepBoth(
        original.id,
        NoteSnapshot(
          rank: 'n',
          title: 'as I have it',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: now,
          updatedAt: now,
          document: null,
        ),
        basedOn: 'change-1',
      );
      final copies = await (harness.database.select(
        harness.database.notes,
      )..where((t) => t.copyCause.isNotNull())).get();
      return (originalId: original.id, copyId: copies.single.id);
    }

    testWithHarness('says so above the note, and leads to the review', (
      tester,
      harness,
    ) async {
      final conflict = await aConflict(harness);

      await openEditor(tester, harness, conflict.copyId);

      check(
        find.textContaining('edited in two places').evaluate(),
      ).isNotEmpty();

      await tester.tap(find.text('Two versions'));
      await tester.pumpAndSettle();

      check(find.byType(ConflictReviewScreen).evaluate()).isNotEmpty();
    });

    testWithHarness('says it from the other side of the conflict too', (
      tester,
      harness,
    ) async {
      // The mark is one fact about two notes, so the note the copy forked
      // off reaches the same review.
      final conflict = await aConflict(harness);

      await openEditor(tester, harness, conflict.originalId);

      check(
        find.textContaining('edited in two places').evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('stops saying it once the conflict is settled', (
      tester,
      harness,
    ) async {
      final conflict = await aConflict(harness);
      await openEditor(tester, harness, conflict.copyId);

      await harness.noteService.keepBothOf(conflict.copyId);
      await tester.pumpAndSettle();

      check(find.textContaining('edited in two places').evaluate()).isEmpty();
    });

    testWithHarness('says nothing on a note that is not a copy', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id);

      check(find.text('Two versions').evaluate()).isEmpty();
    });
  });

  group('a note in the trash', () {
    /// A trashed note, opened the way the trash screen opens one.
    Future<String> openATrashedNote(
      WidgetTester tester,
      TestHarness harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.updateTitle(note.id, 'Groceries');
      await harness.noteService.trash(note.id);
      await openEditor(tester, harness, note.id);
      return note.id;
    }

    testWithHarness('opens read-only, and learns that from the note itself', (
      tester,
      harness,
    ) async {
      // Not from a flag the trash screen passes in: the editor already
      // watches this row, so a note restored underneath it becomes editable
      // without anything having to say so.
      final noteId = await openATrashedNote(tester, harness);

      final title = tester.widget<TextField>(find.byType(TextField).first);
      check(title.readOnly).isTrue();

      await harness.noteService.restore(noteId);
      await tester.pumpAndSettle();

      final live = tester.widget<TextField>(find.byType(TextField).first);
      check(live.readOnly).isFalse();
    });

    testWithHarness('disables the bar but for the more button', (
      tester,
      harness,
    ) async {
      await openATrashedNote(tester, harness);

      IconButton barButton(String tooltip) => tester.widget<IconButton>(
        find.ancestor(
          of: find.byTooltip(tooltip),
          matching: find.byType(IconButton),
        ),
      );

      for (final tooltip in ['Add', 'Colour', 'Formatting']) {
        check(barButton(tooltip).onPressed).isNull();
      }
      check(barButton('More').onPressed).isNotNull();
    });

    testWithHarness('offers restore and delete forever, and nothing else', (
      tester,
      harness,
    ) async {
      // In the trash there is nothing to search, colour or label, so the
      // sheet is its own two entries rather than the live one greyed out.
      await openATrashedNote(tester, harness);
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();

      check(find.text('Deleted just now').evaluate()).isNotEmpty();
      check(find.text('Restore').evaluate()).isNotEmpty();
      check(find.text('Delete forever').evaluate()).isNotEmpty();
      check(find.text('Labels').evaluate()).isEmpty();
      check(find.text('Delete').evaluate()).isEmpty();
    });

    testWithHarness('restoring from the sheet pops the editor', (
      tester,
      harness,
    ) async {
      final noteId = await openATrashedNote(tester, harness);
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();

      check(find.byType(NoteEditorScreen).evaluate()).isEmpty();
      check(
        await harness.noteService.getNote(noteId),
      ).isNotNull().has((note) => note.trashedAt, 'trashedAt').isNull();
    });

    testWithHarness('deleting forever asks, then purges and pops', (
      tester,
      harness,
    ) async {
      final noteId = await openATrashedNote(tester, harness);
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();

      check(find.text('Delete forever?').evaluate()).isNotEmpty();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      check(await harness.noteService.trashedPastWindow()).isEmpty();
      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete forever').last);
      await tester.pumpAndSettle();

      check(find.byType(NoteEditorScreen).evaluate()).isEmpty();
      check(await harness.noteService.trashedPastWindow()).deepEquals([noteId]);
    });

    testWithHarness('deleting forever names what goes with the note', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.updateTitle(note.id, 'Groceries');
      await harness.noteService.keepBoth(
        note.id,
        NoteSnapshot(
          rank: 'n',
          title: 'Groceries, my version',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          document: null,
        ),
        basedOn: 'change-1',
      );
      await harness.noteService.trash(note.id);
      await openEditor(tester, harness, note.id);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();

      check(
        find
            .textContaining(
              'This note holds the earlier versions of 1 other note that '
              'was split off it.',
            )
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('says why a tap does nothing, and offers the way out', (
      tester,
      harness,
    ) async {
      final noteId = await openATrashedNote(tester, harness);

      await tester.tap(find.byType(AppFlowyEditor));
      await tester.pumpAndSettle();
      check(
        find.text('Notes in Trash cannot be edited.').evaluate(),
      ).isNotEmpty();

      // Restoring from the notice keeps the user here: they tapped the note
      // to edit it, and it is now a note they may edit.
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();

      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
      check(
        await harness.noteService.getNote(noteId),
      ).isNotNull().has((note) => note.trashedAt, 'trashedAt').isNull();
    });

    for (final control in ['Pin', 'Archive', 'Add', 'Colour', 'Formatting']) {
      testWithHarness('and says the same for a tap on $control', (
        tester,
        harness,
      ) async {
        // The controls the trash greys out are the most deliberate taps on
        // the screen, and until now the only silent ones.
        await openATrashedNote(tester, harness);

        await tester.tap(find.byTooltip(control));
        await tester.pumpAndSettle();

        check(
          find.text('Notes in Trash cannot be edited.').evaluate(),
        ).isNotEmpty();
      });
    }

    testWithHarness('restoring from a control\'s notice keeps the user here', (
      tester,
      harness,
    ) async {
      final noteId = await openATrashedNote(tester, harness);

      await tester.tap(find.byTooltip('Colour'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();

      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
      check(
        await harness.noteService.getNote(noteId),
      ).isNotNull().has((note) => note.trashedAt, 'trashedAt').isNull();
    });

    testWithHarness('the more button is left out of it, and still opens', (
      tester,
      harness,
    ) async {
      await openATrashedNote(tester, harness);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();

      check(find.text('Delete forever').evaluate()).isNotEmpty();
      check(find.text('Notes in Trash cannot be edited.').evaluate()).isEmpty();
    });

    testWithHarness(
      'is tapped without asking for a keyboard',
      (tester, harness) async {
        // Asserted on the flags rather than on `testTextInput.isVisible`: a
        // test host always builds AppFlowy's desktop selection service, so
        // the path this guards is not reachable from here
        // (`frontend/doc/architecture/things-that-bit-us.md`).
        await openATrashedNote(tester, harness);

        final hook = tester.widget<RaiseKeyboardOnTap>(
          find.byType(RaiseKeyboardOnTap),
        );
        check(hook.enabled).isFalse();
        final editor = tester.widget<AppFlowyEditor>(
          find.byType(AppFlowyEditor),
        );
        check(editor.disableKeyboardService).isTrue();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWithHarness(
      'and keeps the service that copies it where there is no keyboard',
      (tester, harness) async {
        // Nothing to keep down on a desktop, and the service is what carries
        // copy and select-all from a hardware keyboard — which is the copy
        // path there, and the whole point of leaving a read-only note
        // selectable.
        await openATrashedNote(tester, harness);

        final editor = tester.widget<AppFlowyEditor>(
          find.byType(AppFlowyEditor),
        );
        check(editor.disableKeyboardService).isFalse();
      },
      variant: TargetPlatformVariant.desktop(),
    );

    testWithHarness('a live note reports no tap at all', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);

      await tester.tap(find.byType(AppFlowyEditor));
      await tester.pumpAndSettle();

      check(find.text('Notes in Trash cannot be edited.').evaluate()).isEmpty();
    });

    testWithHarness('nor does a live note\'s colour button', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await openEditor(tester, harness, note.id);

      await tester.tap(find.byTooltip('Colour'));
      await tester.pumpAndSettle();

      check(find.byTooltip('Default').evaluate()).isNotEmpty();
      check(find.text('Notes in Trash cannot be edited.').evaluate()).isEmpty();
    });

    testWithHarness(
      'and a live note keeps its keyboard on a touch screen',
      (tester, harness) async {
        final note = await harness.noteService.createNote();
        await openEditor(tester, harness, note.id);

        final editor = tester.widget<AppFlowyEditor>(
          find.byType(AppFlowyEditor),
        );
        check(editor.disableKeyboardService).isFalse();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  });

  testWithHarness(
    'the markup strip takes the bar\'s place, and gives it back',
    (tester, harness) async {
      // Opened the way a note created for this screen is, so its body has the
      // caret: formatting is offered exactly while the caret is there.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id, justCreated: true);
      await tester.tap(find.byTooltip('Formatting'));
      await tester.pumpAndSettle();

      check(find.byType(MarkupToolbar).evaluate()).isNotEmpty();
      check(find.byType(EditorBottomBar).evaluate()).isEmpty();

      await tester.tap(find.byTooltip('Close formatting'));
      await tester.pumpAndSettle();

      check(find.byType(EditorBottomBar).evaluate()).isNotEmpty();
      check(find.byType(MarkupToolbar).evaluate()).isEmpty();
    },
  );

  testWithHarness(
    'a note frozen while the strip is open falls back to the bar',
    (tester, harness) async {
      // Formatting writes the document, so it belongs to the same refusal as
      // the title, the body and the labels — including when the refusal
      // arrives after the strip is already open.
      final note = await harness.noteService.createNote();

      await openEditor(tester, harness, note.id, justCreated: true);
      await tester.tap(find.byTooltip('Formatting'));
      await tester.pumpAndSettle();
      check(find.byType(MarkupToolbar).evaluate()).isNotEmpty();

      await quarantineTheNote(harness, note.id);
      await harness.syncModule.refreshStatus();
      await tester.pumpAndSettle();

      check(find.byType(MarkupToolbar).evaluate()).isEmpty();
      check(find.byType(EditorBottomBar).evaluate()).isNotEmpty();
    },
  );

  group('formatting belongs to the body, not to the title', () {
    /// A note with one line of words in it, so a style button has something
    /// to write an attribute into.
    Future<Note> aNoteWithABody(TestHarness harness) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.recordTransaction(
        noteId: note.id,
        documentJson:
            (Document.blank()..insert([0], [paragraphNode(text: 'hello')]))
                .toJson(),
      );
      return note;
    }

    Finder theTitle() => find.byType(TextField).first;

    /// Puts the note's caret over the body's first word.
    ///
    /// Set on the editor's own state rather than dragged: what is under test
    /// is what the strip does about where the caret is, not how AppFlowy
    /// builds a selection out of a gesture.
    Future<void> selectTheFirstWord(WidgetTester tester) async {
      final editor = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
      editor.editorState.selection = Selection.single(
        path: [0],
        startOffset: 0,
        endOffset: 5,
      );
      await tester.pumpAndSettle();
    }

    /// Puts the note's caret at the start of the body's first line, the way
    /// the screen's own `_addAChecklistLine` puts one back.
    ///
    /// The plain setter, and never a tap: a tap in the body moves Flutter's
    /// focus in a widget test and does not on a device, so tapping would
    /// prove the focus move that costs nothing rather than the one that
    /// matters.
    Future<void> putTheCaretInTheBody(WidgetTester tester) async {
      final editor = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
      editor.editorState.selection = Selection.collapsed(Position(path: [0]));
      await tester.pumpAndSettle();
    }

    /// Whether the bar's formatting button would answer a press.
    bool formattingIsOffered(WidgetTester tester) {
      final button = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.text_format),
          matching: find.byType(IconButton),
        ),
      );
      return button.onPressed != null;
    }

    testWithHarness(
      'tapping the title closes the strip and takes the caret with it',
      (tester, harness) async {
        final note = await aNoteWithABody(harness);

        await openEditor(tester, harness, note.id);
        await selectTheFirstWord(tester);
        await tester.tap(find.byTooltip('Formatting'));
        await tester.pumpAndSettle();
        check(find.byType(MarkupToolbar).evaluate()).isNotEmpty();

        await tester.tap(theTitle());
        await tester.pumpAndSettle();

        check(find.byType(MarkupToolbar).evaluate()).isEmpty();
        check(find.byType(EditorBottomBar).evaluate()).isNotEmpty();
        check(caretIn(tester)).isNull();
        check(formattingIsOffered(tester)).isFalse();
      },
    );

    testWithHarness('and the greyed button opens nothing when it is pressed', (
      tester,
      harness,
    ) async {
      final note = await aNoteWithABody(harness);

      await openEditor(tester, harness, note.id);
      await selectTheFirstWord(tester);
      await tester.tap(theTitle());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Formatting'));
      await tester.pumpAndSettle();

      check(find.byType(MarkupToolbar).evaluate()).isEmpty();
      // The document is what a press would have reached, so it is what says
      // the press reached nothing.
      final stored = await harness.noteService.loadDocumentJson(note.id);
      check(stored).isNotNull().not((it) => it.contains('"bold":true'));
    });

    testWithHarness('tapping back into the body offers formatting again', (
      tester,
      harness,
    ) async {
      // And does not reopen the strip: the user closed nothing and asked for
      // nothing.
      final note = await aNoteWithABody(harness);

      await openEditor(tester, harness, note.id);
      await selectTheFirstWord(tester);
      await tester.tap(find.byTooltip('Formatting'));
      await tester.pumpAndSettle();
      await tester.tap(theTitle());
      await tester.pumpAndSettle();

      await selectTheFirstWord(tester);

      check(formattingIsOffered(tester)).isTrue();
      check(find.byType(MarkupToolbar).evaluate()).isEmpty();
    });

    testWithHarness('an existing note opens with formatting greyed', (
      tester,
      harness,
    ) async {
      // Nothing has the caret on a note opened to be read, so there is no
      // body selection for a style button to act on.
      final note = await aNoteWithABody(harness);

      await openEditor(tester, harness, note.id);

      check(formattingIsOffered(tester)).isFalse();

      await selectTheFirstWord(tester);

      check(formattingIsOffered(tester)).isTrue();
    });

    testWithHarness(
      'a note created for this screen opens with formatting live',
      (tester, harness) async {
        // Its body is autofocused, so the note's one caret is already there.
        final note = await harness.noteService.createNote();

        await openEditor(tester, harness, note.id, justCreated: true);

        check(formattingIsOffered(tester)).isTrue();
      },
    );

    testWithHarness('the body taking the caret takes the title\'s focus', (
      tester,
      harness,
    ) async {
      // The other half of the one-caret rule. AppFlowy hands focus to its own
      // node only for a selection that arrives as a `uiEvent`, so a caret
      // placed with the plain setter -- `_addAChecklistLine`'s restore is the
      // screen's own -- would leave the title painting a second cursor.
      final note = await aNoteWithABody(harness);

      await openEditor(tester, harness, note.id);
      await tester.tap(theTitle());
      await tester.pumpAndSettle();
      check(tester.widget<TextField>(theTitle()).focusNode!.hasFocus).isTrue();

      await putTheCaretInTheBody(tester);

      check(tester.widget<TextField>(theTitle()).focusNode!.hasFocus).isFalse();
      check(caretIn(tester)).isNotNull();
    });

    testWithHarness('and the title takes it back when it is tapped', (
      tester,
      harness,
    ) async {
      // `B026`'s direction, unchanged by the one this task added: the round
      // trip leaves one caret at each end of it.
      final note = await aNoteWithABody(harness);

      await openEditor(tester, harness, note.id);
      await tester.tap(theTitle());
      await tester.pumpAndSettle();
      await putTheCaretInTheBody(tester);

      await tester.tap(theTitle());
      await tester.pumpAndSettle();

      check(caretIn(tester)).isNull();
      check(tester.widget<TextField>(theTitle()).focusNode!.hasFocus).isTrue();
    });

    testWithHarness('the keyboard follows the caret out of the title', (
      tester,
      harness,
    ) async {
      // Handing focus over is not enough on its own: the title's field closes
      // its own IME connection the moment it loses focus, and the keyboard
      // service does not always attach one for the selection that displaced
      // it -- the `selectionExtraInfo` the title set on its way in is still
      // standing, and makes the service return before it attaches anything.
      // So the round trip is the case that matters, not the one-way move.
      // `newline` is the action the editor configures its own connection
      // with, and `next` is the title's.
      final note = await aNoteWithABody(harness);

      await openEditor(tester, harness, note.id);
      await putTheCaretInTheBody(tester);
      await tester.tap(theTitle());
      await tester.pumpAndSettle();
      check(
        tester.testTextInput.setClientArgs!['inputAction'],
      ).equals('TextInputAction.next');

      await putTheCaretInTheBody(tester);

      check(tester.testTextInput.isVisible).isTrue();
      check(
        tester.testTextInput.setClientArgs!['inputAction'],
      ).equals('TextInputAction.newline');
    });

    testWithHarness('a note that refuses edits is left exactly as it was', (
      tester,
      harness,
    ) async {
      // Such a note is built with no keyboard service at all, so the hand-off
      // has nothing to hand anything to and the title keeps its focus. That
      // is what it did before this rule existed, and whether a note that
      // refuses edits should take a caret in the first place is `B030`'s
      // question rather than this one's.
      final note = await aNoteWithABody(harness);
      await holdTheNotesRow(harness, note.id, OutboxHold.needsANewerWriter);

      await openEditor(tester, harness, note.id);
      await tester.tap(theTitle());
      await tester.pumpAndSettle();

      await putTheCaretInTheBody(tester);

      check(tester.widget<TextField>(theTitle()).focusNode!.hasFocus).isTrue();
    });

    testWithHarness('a version arriving under the note is followed', (
      tester,
      harness,
    ) async {
      // A version the account moved on to replaces the whole `EditorState`
      // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`), so the
      // caret the screen watches is on a new object. Watching the old one
      // would leave the title drawing a cursor the body has taken back.
      final notes = ArrivingVersionNoteService(
        harness.database,
        harness.recordGateway,
      );
      addTearDown(notes.dispose);
      final note = await notes.createNote();
      await tester.pumpWidget(
        harness.wrap(
          MultiProvider(
            providers: [Provider<NoteService>.value(value: notes)],
            child: NoteEditorScreen(noteId: note.id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final opened = tester
          .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
          .editorState;
      await tester.tap(theTitle());
      await tester.pumpAndSettle();

      notes.documentJson = jsonEncode(
        (Document.blank()
              ..insert([0], [paragraphNode(text: 'written elsewhere')]))
            .toJson(),
      );
      notes.announceArrival(note.id);
      await tester.pumpAndSettle();
      final arrived = tester
          .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
          .editorState;
      check(identical(arrived, opened), because: 'the state was replaced') //
          .isFalse();

      await putTheCaretInTheBody(tester);

      check(tester.widget<TextField>(theTitle()).focusNode!.hasFocus).isFalse();
      check(opened.selection, because: 'the old state is not written to') //
          .isNull();
    });
  });

  group('the bottom strip and the keyboard', () {
    const keyboard = 300.0;

    testWithHarness('the strip sits on top of the keyboard, not behind it', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditorUnderKeyboard(tester, harness, note.id, height: keyboard);

      final bar = tester.getRect(find.byType(EditorBottomBar));
      check(bar.bottom).equals(screenHeight(tester) - keyboard);
    });

    testWithHarness(
      'the body stops where the strip starts, so the caret is not covered',
      (tester, harness) async {
        // The editor scrolls the caret into its own viewport, and its
        // viewport is the Scaffold's body: what has to be true is that the
        // body ends where the strip begins.
        //
        // The two edges have to *meet*, not merely not overlap. Behind the
        // keyboard they do not overlap either — the body stops at the top of
        // the keyboard and the strip is below it, with the keyboard's height
        // between them — so anything weaker than equality passes on the
        // broken layout as well.
        final note = await harness.noteService.createNote();

        await openEditorUnderKeyboard(
          tester,
          harness,
          note.id,
          height: keyboard,
        );

        final body = tester.getRect(find.byType(AppFlowyEditor));
        final bar = tester.getRect(find.byType(EditorBottomBar));
        check(body.bottom).equals(bar.top);
      },
    );

    testWithHarness('the markup toolbar is lifted the same way', (
      tester,
      harness,
    ) async {
      // Formatting is what is reached for mid-sentence, with the keyboard
      // up, so the row that replaces the bar has to arrive in its place.
      final note = await harness.noteService.createNote();

      await openEditorUnderKeyboard(
        tester,
        harness,
        note.id,
        height: keyboard,
        justCreated: true,
      );
      await tester.tap(find.byTooltip('Formatting'));
      await tester.pumpAndSettle();

      final toolbar = tester.getRect(find.byType(MarkupToolbar));
      check(toolbar.bottom).equals(screenHeight(tester) - keyboard);
    });

    testWithHarness('with no keyboard the strip stays at the screen edge', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();

      await openEditorUnderKeyboard(tester, harness, note.id, height: 0);

      final bar = tester.getRect(find.byType(EditorBottomBar));
      check(bar.bottom).equals(screenHeight(tester));
    });
  });

  testWithHarness('bold on a selection survives a save and a reopen', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.noteService.recordTransaction(
      noteId: note.id,
      documentJson:
          (Document.blank()..insert([0], [paragraphNode(text: 'hello')]))
              .toJson(),
    );

    await tester.pumpWidget(harness.wrap(_EditorLauncher(noteId: note.id)));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // The selection is set on the editor's own state rather than by
    // dragging: what is under test is what the toolbar does with a
    // selection, not how AppFlowy builds one from a gesture.
    final opened = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
    opened.editorState.selection = Selection.single(
      path: [0],
      startOffset: 0,
      endOffset: 5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Formatting'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Bold'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    final stored = await harness.noteService.loadDocumentJson(note.id);
    check(stored).isNotNull().contains('"bold":true');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final reopened = tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor));
    final delta = reopened.editorState.document.nodeAtPath([0])!.delta!;
    final attributes = delta
        .slice(0, 1)
        .whereType<TextInsert>()
        .first
        .attributes;
    check(attributes).isNotNull().containsKey('bold');
  });

  testWithHarness('popping the editor while the session is still opening', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    final pending = PendingNoteService(harness.database, harness.recordGateway);

    await tester.pumpWidget(
      harness.wrap(
        MultiProvider(
          providers: [Provider<NoteService>.value(value: pending)],
          child: NoteEditorScreen(noteId: note.id),
        ),
      ),
    );
    check(find.byType(CircularProgressIndicator).evaluate()).isNotEmpty();

    await tester.pumpWidget(const SizedBox());
    // The session resolves anyway: the screen is gone, but the load it
    // started is not cancellable and still has a callback attached. The
    // title has to differ from the controller's, or the write the callback
    // makes to it collapses into a no-op and proves nothing.
    pending.completeLoad(note.copyWith(title: 'Draft'));
    await tester.pumpAndSettle();

    check(
      pending.flushedNoteIds,
      because: 'the session that arrived too late has to be disposed here',
    ).deepEquals([note.id]);
  });

  testWithHarness('the editor finds its services on a pushed route', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(_EditorLauncher(noteId: note.id)));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // A pushed route is inserted as a sibling of `home` in the Navigator's
    // overlay, not as its descendant, so anything provided inside `home` is
    // invisible from here. This is the property `app.dart`'s provider list
    // is placed above `MaterialApp` to keep.
    check(tester.takeException()).isNull();
    check(find.widgetWithText(TextField, 'Title').evaluate()).isNotEmpty();
  });

  group('checkboxes over a note', () {
    /// A note with [blocks] already in it, saved the way an edit saves one.
    Future<String> aNoteSaying(TestHarness harness, List<Node> blocks) async {
      final note = await harness.noteService.createNote();
      final document = Document.blank()..insert([0], blocks);
      await harness.noteService.recordTransaction(
        noteId: note.id,
        documentJson: document.toJson(),
      );
      return note.id;
    }

    EditorState bodyOf(WidgetTester tester) =>
        tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

    List<String> linesOf(WidgetTester tester) => ChecklistView(
      bodyOf(tester),
    ).lines.map((line) => line.delta!.toPlainText()).toList();

    Future<void> chooseFromTheAddSheet(
      WidgetTester tester,
      String entry,
    ) async {
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
    }

    Future<void> openTheMenu(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Checkbox options'));
      await tester.pumpAndSettle();
    }

    /// Whether [ancestor] is above [of] in the *render* tree, which is the
    /// only tree an `OverlayPortal` moves anything in.
    bool paintsInside(RenderObject ancestor, RenderObject of) {
      for (RenderObject? node = of.parent; node != null; node = node.parent) {
        if (identical(node, ancestor)) return true;
      }
      return false;
    }

    Future<void> tickLine(WidgetTester tester, int index) async {
      await tester.tap(find.byType(NoteCheckbox).at(index));
      // Long enough for the history debounce the transaction arms.
      await tester.pump(const Duration(milliseconds: 100));
    }

    /// Ticks the line whose words are [text], wherever it has got to.
    Future<void> tickTheOneSaying(WidgetTester tester, String text) async {
      final view = ChecklistView(bodyOf(tester));
      await view.setChecked(
        view.lines.firstWhere((line) => line.delta!.toPlainText() == text),
        checked: true,
      );
      await tester.pumpAndSettle();
    }

    /// Nests the line whose words are [text] under the one above it.
    Future<void> nestTheOneSaying(WidgetTester tester, String text) async {
      final view = ChecklistView(bodyOf(tester));
      await view.setIndent(
        view.lines.firstWhere((line) => line.delta!.toPlainText() == text),
        indent: 1,
      );
      await tester.pumpAndSettle();
    }

    Finder blockSaying(WidgetTester tester, String text) => find.byKey(
      ChecklistView(
        bodyOf(tester),
      ).lines.firstWhere((line) => line.delta!.toPlainText() == text).key,
    );

    testWithHarness('a line lifted for a drag stays under the two bars', (
      tester,
      harness,
    ) async {
      // A `Scaffold` paints its body before the app bar and before the bottom
      // strip, so a line lifted into the note's own overlay goes under both.
      // Lifted into the route's, which covers the whole screen, it would
      // slide across the chrome instead.
      final noteId = await aNoteSaying(harness, [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await openEditor(tester, harness, noteId);
      await chooseFromTheAddSheet(tester, 'Checkboxes');
      final milk = bodyOf(tester).document.root.children.first;
      // The row the line stands in and not the block inside it: one whole
      // line of travel is the slot the drop lands in, which is half again as
      // tall as the block (`widgets/note_line_row.dart`).
      final line = tester
          .getRect(
            find
                .ancestor(
                  of: find.byKey(milk.key),
                  matching: find.byType(NoteLineRow),
                )
                .first,
          )
          .height;

      final start = tester.getCenter(find.byType(NoteDragHandle).first);
      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(0, kTouchSlop + 1));
      await tester.pump();
      await gesture.moveTo(start + Offset(0, line * 1.6));
      await tester.pumpAndSettle();

      check(
        paintsInside(
          tester.renderObject(find.byType(HashtagLabelPicker)),
          tester.renderObject(find.byKey(milk.key)),
        ),
        because: 'the lifted line renders inside the note, not over it',
      ).isTrue();

      await gesture.up();
      await tester.pumpAndSettle();
      check(linesOf(tester)).deepEquals(['bread', 'milk']);
    });

    testWithHarness('the add sheet turns them on, and every line gets one', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [
        headingNode(level: 1, text: 'Shopping'),
        paragraphNode(text: '• milk'),
        paragraphNode(text: 'bread'),
      ]);
      await openEditor(tester, harness, noteId);

      await chooseFromTheAddSheet(tester, 'Checkboxes');

      check(find.byType(NoteCheckbox).evaluate()).length.equals(3);
      // Nothing about the three lines changed but the box in front of them —
      // the heading is still a heading, and the marked line still reads its
      // marker as text.
      check(
        bodyOf(tester).document.root.children.map((n) => n.type),
      ).deepEquals([
        HeadingBlockKeys.type,
        ParagraphBlockKeys.type,
        ParagraphBlockKeys.type,
      ]);
      check(
        bodyOf(
          tester,
        ).document.root.children.map((n) => n.delta!.toPlainText()),
      ).deepEquals(['Shopping', '• milk', 'bread']);
    });

    testWithHarness('and the entry goes away while they are on', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [paragraphNode(text: 'milk')]);
      await openEditor(tester, harness, noteId);
      await chooseFromTheAddSheet(tester, 'Checkboxes');

      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      check(find.text('Checkboxes').evaluate()).isEmpty();
      check(find.text('Drawing').evaluate()).isNotEmpty();
    });

    testWithHarness('while the two that are not built still say so', (
      tester,
      harness,
    ) async {
      // The bar reports every choice now; only this screen knows which of
      // them leads anywhere.
      final noteId = await aNoteSaying(harness, [paragraphNode(text: 'milk')]);
      await openEditor(tester, harness, noteId);

      await chooseFromTheAddSheet(tester, 'Drawing');

      check(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.text('Drawing'),
            )
            .evaluate(),
      ).isNotEmpty();
      check(find.text('This is not built yet.').evaluate()).isNotEmpty();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    });

    testWithHarness('the title carries no menu until they are on', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [paragraphNode(text: 'milk')]);
      await openEditor(tester, harness, noteId);

      check(find.byTooltip('Checkbox options').evaluate()).isEmpty();

      await chooseFromTheAddSheet(tester, 'Checkboxes');

      check(find.byTooltip('Checkbox options').evaluate()).isNotEmpty();
    });

    testWithHarness(
      'and the menu offers hide alone until something is ticked',
      (tester, harness) async {
        final noteId = await aNoteSaying(harness, [
          paragraphNode(text: 'milk'),
          paragraphNode(text: 'bread'),
        ]);
        await openEditor(tester, harness, noteId);
        await chooseFromTheAddSheet(tester, 'Checkboxes');

        await openTheMenu(tester);
        check(find.text('Hide checkboxes').evaluate()).isNotEmpty();
        check(find.text('Uncheck all items').evaluate()).isEmpty();
        check(find.text('Delete checked items').evaluate()).isEmpty();
        await tester.tapAt(Offset.zero);
        await tester.pumpAndSettle();

        await tickLine(tester, 0);
        await openTheMenu(tester);

        check(find.text('Uncheck all items').evaluate()).isNotEmpty();
        check(find.text('Delete checked items').evaluate()).isNotEmpty();
      },
    );

    testWithHarness('uncheck all clears the ticks and keeps the boxes', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await openEditor(tester, harness, noteId);
      await chooseFromTheAddSheet(tester, 'Checkboxes');
      await tickLine(tester, 0);

      await openTheMenu(tester);
      await tester.tap(find.text('Uncheck all items'));
      await tester.pumpAndSettle();

      check(ChecklistView(bodyOf(tester)).hasCheckedItems).isFalse();
      check(find.byType(NoteCheckbox).evaluate()).length.equals(2);
    });

    testWithHarness('delete checked removes those lines and keeps the boxes', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await openEditor(tester, harness, noteId);
      await chooseFromTheAddSheet(tester, 'Checkboxes');
      await tickLine(tester, 0);

      await openTheMenu(tester);
      await tester.tap(find.text('Delete checked items'));
      await tester.pumpAndSettle();

      check(linesOf(tester)).deepEquals(['bread']);
      check(ChecklistView(bodyOf(tester)).isShowing).isTrue();
    });

    group('hiding a list that has ticks in it', () {
      Future<void> openATickedList(
        WidgetTester tester,
        TestHarness harness,
      ) async {
        final noteId = await aNoteSaying(harness, [
          paragraphNode(text: 'milk'),
          paragraphNode(text: 'bread'),
        ]);
        await openEditor(tester, harness, noteId);
        await chooseFromTheAddSheet(tester, 'Checkboxes');
        await tickLine(tester, 0);
        await openTheMenu(tester);
        await tester.tap(find.text('Hide checkboxes'));
        await tester.pumpAndSettle();
      }

      testWithHarness('asks first', (tester, harness) async {
        await openATickedList(tester, harness);

        check(find.text('Delete checked items?').evaluate()).isNotEmpty();
        check(find.text('Delete').evaluate()).isNotEmpty();
        check(find.text('Keep').evaluate()).isNotEmpty();
      });

      testWithHarness('and dismissing it changes nothing at all', (
        tester,
        harness,
      ) async {
        await openATickedList(tester, harness);

        await tester.tapAt(Offset.zero);
        await tester.pumpAndSettle();

        check(
          find.text('Delete checked items?').evaluate(),
          because: 'tapping outside the dialog has to dismiss it',
        ).isEmpty();
        check(ChecklistView(bodyOf(tester)).isShowing).isTrue();
        check(ChecklistView(bodyOf(tester)).hasCheckedItems).isTrue();
        // `milk` was ticked and sank below `bread`, and a dialog that
        // changed nothing has not put it back.
        check(linesOf(tester)).deepEquals(['bread', 'milk']);
      });

      testWithHarness('Keep leaves the text and takes the ticks', (
        tester,
        harness,
      ) async {
        await openATickedList(tester, harness);

        await tester.tap(find.text('Keep'));
        await tester.pumpAndSettle();

        // Hiding leaves every line where the sinking put it: the order the
        // reader last saw is the order they keep.
        check(linesOf(tester)).deepEquals(['bread', 'milk']);
        check(find.byType(NoteCheckbox).evaluate()).isEmpty();
        check(ChecklistView(bodyOf(tester)).hasCheckedItems).isFalse();
      });

      testWithHarness('Delete takes the ticked lines with it', (
        tester,
        harness,
      ) async {
        await openATickedList(tester, harness);

        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        check(linesOf(tester)).deepEquals(['bread']);
        check(find.byType(NoteCheckbox).evaluate()).isEmpty();
      });

      testWithHarness('and showing them again gives every line an empty box', (
        tester,
        harness,
      ) async {
        // Ticks do not survive hiding, which is what Keep does.
        await openATickedList(tester, harness);
        await tester.tap(find.text('Keep'));
        await tester.pumpAndSettle();

        await chooseFromTheAddSheet(tester, 'Checkboxes');

        check(find.byType(NoteCheckbox).evaluate()).length.equals(2);
        check(find.byIcon(Icons.check_box).evaluate()).isEmpty();
      });
    });

    group('the checked section', () {
      /// A note whose three lines are on screen with their boxes showing.
      Future<String> aShoppingList(
        WidgetTester tester,
        TestHarness harness,
      ) async {
        final noteId = await aNoteSaying(harness, [
          paragraphNode(text: 'fruit'),
          paragraphNode(text: 'apples'),
          paragraphNode(text: 'bread'),
        ]);
        await openEditor(tester, harness, noteId);
        await chooseFromTheAddSheet(tester, 'Checkboxes');
        return noteId;
      }

      testWithHarness('no header stands over a list with nothing ticked', (
        tester,
        harness,
      ) async {
        await aShoppingList(tester, harness);

        check(find.byType(CheckedSectionHeader).evaluate()).isEmpty();
      });

      testWithHarness('the first tick raises one, and it counts', (
        tester,
        harness,
      ) async {
        await aShoppingList(tester, harness);

        await tickTheOneSaying(tester, 'apples');

        check(find.text('1 checked item').evaluate()).isNotEmpty();

        await tickTheOneSaying(tester, 'bread');

        check(find.text('2 checked items').evaluate()).isNotEmpty();
        check(find.text('1 checked item').evaluate()).isEmpty();
      });

      testWithHarness('collapsing it takes the ticked lines and leaves it', (
        tester,
        harness,
      ) async {
        await aShoppingList(tester, harness);
        await tickTheOneSaying(tester, 'apples');

        await tester.tap(find.byType(CheckedSectionHeader));
        await tester.pumpAndSettle();

        check(blockSaying(tester, 'apples').evaluate()).isEmpty();
        check(blockSaying(tester, 'fruit').evaluate()).isNotEmpty();
        check(find.text('1 checked item').evaluate()).isNotEmpty();
      });

      testWithHarness('and the fold is the screen\'s, never the note\'s', (
        tester,
        harness,
      ) async {
        // It does not sync, it is not undoable, and a reopened note is
        // expanded: what the reader last folded away is not something they
        // wrote.
        final noteId = await aNoteSaying(harness, [
          paragraphNode(text: 'fruit'),
          paragraphNode(text: 'apples'),
        ]);
        await tester.pumpWidget(harness.wrap(_EditorLauncher(noteId: noteId)));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await chooseFromTheAddSheet(tester, 'Checkboxes');
        await tickTheOneSaying(tester, 'apples');
        await tester.tap(find.byType(CheckedSectionHeader));
        await tester.pumpAndSettle();
        check(blockSaying(tester, 'apples').evaluate()).isEmpty();

        final stored = await harness.noteService.loadDocumentJson(noteId);
        check(stored).isNotNull().not((it) => it.contains('collapsed'));

        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        check(blockSaying(tester, 'apples').evaluate()).isNotEmpty();
      });

      testWithHarness('a ticked child is drawn under a copy of its parent', (
        tester,
        harness,
      ) async {
        await aShoppingList(tester, harness);
        await nestTheOneSaying(tester, 'apples');

        await tickTheOneSaying(tester, 'apples');

        final copy = find.byType(DuplicatedParentLine);
        check(copy.evaluate()).length.equals(1);
        check(
          tester.widget<DuplicatedParentLine>(copy).parent.delta!.toPlainText(),
        ).equals('fruit');
        // One line shown in two places, never two lines: the real `fruit` is
        // still up in the unticked list, unticked.
        check(
          ChecklistView(
            bodyOf(tester),
          ).lines.map((l) => l.delta!.toPlainText()),
        ).deepEquals(['fruit', 'bread', 'apples']);
        check(
          tester.getRect(blockSaying(tester, 'fruit')).top,
        ).isLessThan(tester.getRect(copy).top);
      });

      testWithHarness('two ticked children read under one copy', (
        tester,
        harness,
      ) async {
        final noteId = await aNoteSaying(harness, [
          paragraphNode(text: 'fruit'),
          paragraphNode(text: 'apples'),
          paragraphNode(text: 'pears'),
        ]);
        await openEditor(tester, harness, noteId);
        await chooseFromTheAddSheet(tester, 'Checkboxes');
        await nestTheOneSaying(tester, 'apples');
        await nestTheOneSaying(tester, 'pears');

        await tickTheOneSaying(tester, 'apples');
        await tickTheOneSaying(tester, 'pears');

        check(find.byType(DuplicatedParentLine).evaluate()).length.equals(1);
      });

      testWithHarness('collapsing takes the copy with the lines it heads', (
        tester,
        harness,
      ) async {
        await aShoppingList(tester, harness);
        await nestTheOneSaying(tester, 'apples');
        await tickTheOneSaying(tester, 'apples');

        await tester.tap(find.byType(CheckedSectionHeader));
        await tester.pumpAndSettle();

        check(find.byType(DuplicatedParentLine).evaluate()).isEmpty();
        check(find.byType(CheckedSectionHeader).evaluate()).isNotEmpty();
      });

      testWithHarness('a tap on either drawn row misses the line below', (
        tester,
        harness,
      ) async {
        await aShoppingList(tester, harness);
        await nestTheOneSaying(tester, 'apples');
        await tickTheOneSaying(tester, 'apples');
        final editorState = bodyOf(tester);
        editorState.selection = Selection.collapsed(
          Position(path: [0], offset: 1),
        );
        await tester.pumpAndSettle();
        final caret = editorState.selection;

        await tester.tapAt(tester.getCenter(find.byType(DuplicatedParentLine)));
        await tester.pumpAndSettle();
        // The caret is dropped, the way a tap on the note's own header drops
        // it — and never handed to the ticked line the copy stands over,
        // which is what a row the document does not hold would otherwise do.
        check(editorState.selection, because: 'the copy answers no tap') //
            .isNull();

        // The header is a control of its own and takes the tap before the
        // editor sees it: the section folds, and the caret stays put.
        editorState.selection = caret;
        await tester.pumpAndSettle();
        await tester.tapAt(tester.getCenter(find.text('1 checked item')));
        await tester.pumpAndSettle();

        check(find.byType(DuplicatedParentLine).evaluate()).isEmpty();
        check(editorState.selection).equals(caret);
      });

      testWithHarness('a tap still finds an unticked line over a fold', (
        tester,
        harness,
      ) async {
        // A folded ticked line renders nothing, so it covers nothing — and
        // the editor resolves a tap against the rectangles its lines cover.
        await aShoppingList(tester, harness);
        await tickTheOneSaying(tester, 'apples');
        await tester.tap(find.byType(CheckedSectionHeader));
        await tester.pumpAndSettle();

        await tester.tapAt(tester.getCenter(blockSaying(tester, 'bread')));
        await tester.pumpAndSettle();

        final editorState = bodyOf(tester);
        check(editorState.getNodeAtPath(editorState.selection!.start.path))
            .isNotNull()
            .has((line) => line.delta!.toPlainText(), 'line') //
            .equals('bread');
      });

      testWithHarness('a nested line is inset, gutter and words together', (
        tester,
        harness,
      ) async {
        await aShoppingList(tester, harness);
        final was = tester.getRect(blockSaying(tester, 'apples'));

        await nestTheOneSaying(tester, 'apples');

        final now = tester.getRect(blockSaying(tester, 'apples'));
        check(now.left).equals(was.left + NoteLineGutter.indentStep);
        check(
          tester.getRect(blockSaying(tester, 'fruit')).left,
          because: 'only the nested line moves',
        ).equals(was.left);
      });
    });

    group('clearing a line, and adding one', () {
      /// A note showing its boxes over [reading].
      Future<String> aListSaying(
        WidgetTester tester,
        TestHarness harness,
        List<String> reading,
      ) async {
        final noteId = await aNoteSaying(harness, [
          for (final text in reading) paragraphNode(text: text),
        ]);
        await openEditor(tester, harness, noteId);
        await chooseFromTheAddSheet(tester, 'Checkboxes');
        return noteId;
      }

      /// The cross on the row of the line whose words are [text].
      Finder theClearOn(WidgetTester tester, String text) => find.descendant(
        of: find
            .ancestor(
              of: blockSaying(tester, text),
              matching: find.byType(NoteLineRow),
            )
            .first,
        matching: find.byIcon(Icons.close),
      );

      Node theLineSaying(WidgetTester tester, String text) => ChecklistView(
        bodyOf(tester),
      ).lines.firstWhere((line) => line.delta!.toPlainText() == text);

      /// Puts the caret in the line whose words are [text].
      Future<void> caretInto(WidgetTester tester, String text) async {
        final editorState = bodyOf(tester);
        editorState.selection = Selection.collapsed(
          Position(path: theLineSaying(tester, text).path, offset: 0),
        );
        await tester.pumpAndSettle();
      }

      /// The words of the line the caret is in, and where in them it sits.
      (String, int)? caretOf(WidgetTester tester) {
        final editorState = bodyOf(tester);
        final selection = editorState.selection;
        if (selection == null) return null;
        final line = editorState.getNodeAtPath(selection.start.path);
        if (line == null) return null;
        return (line.delta?.toPlainText() ?? '', selection.start.offset);
      }

      testWithHarness('the line the caret is in carries the cross, alone', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk', 'bread', 'jam']);

        await caretInto(tester, 'bread');

        check(theClearOn(tester, 'bread').evaluate()).length.equals(1);
        check(
          find.byIcon(Icons.close).evaluate(),
          because: 'no other line carries one',
        ).length.equals(1);
      });

      testWithHarness('a word selected inside one line still carries it', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk', 'bread']);
        final editorState = bodyOf(tester);

        editorState.selection = Selection(
          start: Position(path: theLineSaying(tester, 'bread').path, offset: 0),
          end: Position(path: theLineSaying(tester, 'bread').path, offset: 5),
        );
        await tester.pumpAndSettle();

        check(theClearOn(tester, 'bread').evaluate()).length.equals(1);
      });

      testWithHarness('a selection across two lines carries none', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk', 'bread']);
        final editorState = bodyOf(tester);

        editorState.selection = Selection(
          start: Position(path: theLineSaying(tester, 'milk').path, offset: 0),
          end: Position(path: theLineSaying(tester, 'bread').path, offset: 2),
        );
        await tester.pumpAndSettle();

        check(find.byIcon(Icons.close).evaluate()).isEmpty();
      });

      testWithHarness('the cross takes the line and its ticked child', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['fruit', 'apples', 'bread']);
        await nestTheOneSaying(tester, 'apples');
        await tickTheOneSaying(tester, 'apples');
        await caretInto(tester, 'fruit');

        await tester.tap(theClearOn(tester, 'fruit'));
        await tester.pumpAndSettle();

        check(linesOf(tester)).deepEquals(['bread']);
        // The header counted a line that is now gone, and reads off the
        // survivors rather than off a stored number.
        check(find.byType(CheckedSectionHeader).evaluate()).isEmpty();
        check(find.byType(DuplicatedParentLine).evaluate()).isEmpty();
      });

      testWithHarness('and one undo brings the family back', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['fruit', 'apples', 'bread']);
        await nestTheOneSaying(tester, 'apples');
        await tickTheOneSaying(tester, 'apples');
        await caretInto(tester, 'fruit');
        await tester.tap(theClearOn(tester, 'fruit'));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Undo'));
        await tester.pumpAndSettle();

        check(linesOf(tester)).deepEquals(['fruit', 'bread', 'apples']);
        final apples = theLineSaying(tester, 'apples');
        check(ChecklistView.isChecked(apples)).isTrue();
        check(ChecklistOrder.isIndented(apples)).isTrue();
      });

      testWithHarness('a nested line goes alone, and its parent stays', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['fruit', 'apples', 'bread']);
        await nestTheOneSaying(tester, 'apples');
        await caretInto(tester, 'apples');

        await tester.tap(theClearOn(tester, 'apples'));
        await tester.pumpAndSettle();

        check(linesOf(tester)).deepEquals(['fruit', 'bread']);
      });

      testWithHarness('the caret lands in the line the group read before', (
        tester,
        harness,
      ) async {
        // The keyboard stays up, so clearing several items is a run of taps.
        await aListSaying(tester, harness, ['milk', 'bread', 'jam']);
        await caretInto(tester, 'bread');

        await tester.tap(theClearOn(tester, 'bread'));
        await tester.pumpAndSettle();

        check(caretOf(tester)).equals(('jam', 0));
      });

      testWithHarness('a note in the trash carries neither control', (
        tester,
        harness,
      ) async {
        final noteId = await aListSaying(tester, harness, ['milk']);
        await caretInto(tester, 'milk');
        check(find.byIcon(Icons.close).evaluate()).isNotEmpty();
        check(find.byType(AddListItemRow).evaluate()).isNotEmpty();

        await harness.noteService.trash(noteId);
        await tester.pumpAndSettle();

        check(find.byIcon(Icons.close).evaluate()).isEmpty();
        check(find.byType(AddListItemRow).evaluate()).isEmpty();

        // And tapping the line does not bring the cross back, which is the
        // gesture that would put it there on a note the device may write.
        await tester.tap(blockSaying(tester, 'milk'));
        await tester.pumpAndSettle();

        check(find.byIcon(Icons.close).evaluate()).isEmpty();
      });

      testWithHarness('and a note frozen by sync does the same', (
        tester,
        harness,
      ) async {
        final noteId = await aListSaying(tester, harness, ['milk']);
        await caretInto(tester, 'milk');

        await quarantineTheNote(harness, noteId);
        await harness.syncModule.refreshStatus();
        await tester.pumpAndSettle();

        check(find.byIcon(Icons.close).evaluate()).isEmpty();
        check(find.byType(AddListItemRow).evaluate()).isEmpty();
      });

      testWithHarness('a note not showing its boxes carries neither', (
        tester,
        harness,
      ) async {
        final noteId = await aNoteSaying(harness, [
          paragraphNode(text: 'milk'),
        ]);
        await openEditor(tester, harness, noteId);
        final editorState = bodyOf(tester);
        editorState.selection = Selection.collapsed(
          Position(path: [0], offset: 0),
        );
        await tester.pumpAndSettle();

        check(find.byIcon(Icons.close).evaluate()).isEmpty();
        check(find.byType(AddListItemRow).evaluate()).isEmpty();
      });

      testWithHarness('the row stands after the last unticked line', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk', 'bread', 'jam']);

        await tickTheOneSaying(tester, 'jam');

        final row = find.byType(AddListItemRow);
        check(row.evaluate()).length.equals(1);
        check(tester.getRect(row).top) //
            .isGreaterThan(tester.getRect(blockSaying(tester, 'bread')).top);
        check(
          tester.getRect(row).top,
          because: 'and above the checked section it heads',
        ).isLessThan(tester.getRect(find.byType(CheckedSectionHeader)).top);
      });

      testWithHarness('and above the header when every line is ticked', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk']);

        await tickTheOneSaying(tester, 'milk');

        final row = find.byType(AddListItemRow);
        check(row.evaluate()).length.equals(1);
        check(
          tester.getRect(row).top,
        ).isLessThan(tester.getRect(find.byType(CheckedSectionHeader)).top);
      });

      testWithHarness('and stands even over a folded checked section', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk']);
        await tickTheOneSaying(tester, 'milk');

        await tester.tap(find.byType(CheckedSectionHeader));
        await tester.pumpAndSettle();

        check(find.byType(AddListItemRow).evaluate()).length.equals(1);
      });

      testWithHarness('tapping it appends a line and puts the caret in it', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk', 'bread']);
        await tickTheOneSaying(tester, 'bread');

        await tester.tap(find.byType(AddListItemRow));
        await tester.pumpAndSettle();

        check(linesOf(tester)).deepEquals(['milk', '', 'bread']);
        check(caretOf(tester)).equals(('', 0));
      });

      testWithHarness('a note cleared to nothing keeps only the row', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk']);
        await caretInto(tester, 'milk');

        await tester.tap(theClearOn(tester, 'milk'));
        await tester.pumpAndSettle();

        check(bodyOf(tester).document.root.children).isEmpty();
        check(find.byType(NoteCheckbox).evaluate()).isEmpty();
        check(find.byType(AddListItemRow).evaluate()).length.equals(1);
      });

      testWithHarness('and the row puts a line back that can be typed in', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk']);
        await caretInto(tester, 'milk');
        await tester.tap(theClearOn(tester, 'milk'));
        await tester.pumpAndSettle();

        await tester.tap(find.byType(AddListItemRow));
        await tester.pumpAndSettle();

        // The caret is in the new line -- which the editor's footer drops a
        // frame after any touch in it, and this row puts back.
        check(caretOf(tester)).equals(('', 0));
        final editorState = bodyOf(tester);
        await editorState.insertTextAtPosition(
          'jam',
          position: editorState.selection!.start,
        );
        await tester.pumpAndSettle();

        check(linesOf(tester)).deepEquals(['jam']);
        check(find.byType(NoteCheckbox).evaluate()).length.equals(1);
      });

      testWithHarness('deleting the ticked items may leave the note bare', (
        tester,
        harness,
      ) async {
        await aListSaying(tester, harness, ['milk']);
        await tickTheOneSaying(tester, 'milk');

        await openTheMenu(tester);
        await tester.tap(find.text('Delete checked items'));
        await tester.pumpAndSettle();

        check(bodyOf(tester).document.root.children).isEmpty();
        check(find.byType(AddListItemRow).evaluate()).length.equals(1);
      });

      testWithHarness('but turning the boxes off with them leaves a line', (
        tester,
        harness,
      ) async {
        // No row and no boxes afterwards, so the note has to keep somewhere
        // to type.
        await aListSaying(tester, harness, ['milk']);
        await tickTheOneSaying(tester, 'milk');

        await openTheMenu(tester);
        await tester.tap(find.text('Hide checkboxes'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        check(linesOf(tester)).deepEquals(['']);
        check(find.byType(AddListItemRow).evaluate()).isEmpty();
      });

      testWithHarness('a note cleared to nothing survives being reopened', (
        tester,
        harness,
      ) async {
        final noteId = await aNoteSaying(harness, [
          paragraphNode(text: 'milk'),
        ]);
        await tester.pumpWidget(harness.wrap(_EditorLauncher(noteId: noteId)));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await chooseFromTheAddSheet(tester, 'Checkboxes');
        await caretInto(tester, 'milk');
        await tester.tap(theClearOn(tester, 'milk'));
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        check(bodyOf(tester).document.root.children).isEmpty();
        check(find.byType(AddListItemRow).evaluate()).length.equals(1);
      });
    });

    testWithHarness('the mode and the ticks survive closing the note', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await tester.pumpWidget(harness.wrap(_EditorLauncher(noteId: noteId)));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await chooseFromTheAddSheet(tester, 'Checkboxes');
      await tickLine(tester, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      check(ChecklistView(bodyOf(tester)).isShowing).isTrue();
      check(find.byIcon(Icons.check_box).evaluate()).length.equals(1);
      // It is all inside `content_json`, so it reaches another device as
      // part of the note's ordinary snapshot and nothing else changed.
      final stored = await harness.noteService.loadDocumentJson(noteId);
      check(stored).isNotNull()
        ..contains('"checkboxes":true')
        ..contains('"checked":true');
    });

    testWithHarness('a note in the trash shows its boxes and refuses them', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [paragraphNode(text: 'milk')]);
      await openEditor(tester, harness, noteId);
      await chooseFromTheAddSheet(tester, 'Checkboxes');
      await harness.noteService.trash(noteId);
      await tester.pumpAndSettle();

      check(find.byType(NoteCheckbox).evaluate()).isNotEmpty();
      await tester.tap(find.byType(NoteCheckbox).first);
      await tester.pump(const Duration(milliseconds: 100));
      check(ChecklistView(bodyOf(tester)).hasCheckedItems).isFalse();

      // The menu writes, all three of it, so it is greyed with the rest of
      // the note's controls -- and says why, the way they do.
      final menu = tester.widget<IconButton>(
        find.ancestor(
          of: find.byTooltip('Checkbox options'),
          matching: find.byType(IconButton),
        ),
      );
      check(menu.onPressed).isNull();
      await tester.tap(find.byTooltip('Checkbox options'));
      await tester.pumpAndSettle();
      check(
        find.text('Notes in Trash cannot be edited.').evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('and a note frozen by sync does the same, silently', (
      tester,
      harness,
    ) async {
      final noteId = await aNoteSaying(harness, [paragraphNode(text: 'milk')]);
      await openEditor(tester, harness, noteId);
      await chooseFromTheAddSheet(tester, 'Checkboxes');
      await quarantineTheNote(harness, noteId);
      await harness.syncModule.refreshStatus();
      await tester.pumpAndSettle();

      check(find.byType(NoteCheckbox).evaluate()).isNotEmpty();
      final menu = tester.widget<IconButton>(
        find.ancestor(
          of: find.byTooltip('Checkbox options'),
          matching: find.byType(IconButton),
        ),
      );
      check(menu.onPressed).isNull();
      // Nothing to offer and nothing to undo, so nothing is said: sync
      // already says why in the strip above the note.
      await tester.tap(find.byTooltip('Checkbox options'));
      await tester.pumpAndSettle();
      check(find.byType(SnackBar).evaluate()).isEmpty();
    });
  });

  group('putting a picture on the note', () {
    /// The editor with [source] behind the two picture entries.
    ///
    /// The provider is nested under the harness's rather than added to it,
    /// because this is the only screen that asks for one and the app wires it
    /// through `NotesModule` exactly the same way.
    Future<String> openEditorWith(
      WidgetTester tester,
      TestHarness harness,
      FakeImageSource source,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.syncModule.refreshStatus();
      await tester.pumpWidget(
        harness.wrap(
          Provider<NoteImageSource>.value(
            value: source,
            child: NoteEditorScreen(noteId: note.id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return note.id;
    }

    Future<void> chooseFromTheAddSheet(
      WidgetTester tester,
      String entry,
    ) async {
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
    }

    List<String?> addSheetEntries(WidgetTester tester) => tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => (tile.title! as Text).data)
        .toList(growable: false);

    testWithHarness('Add image opens the gallery, not the placeholder', (
      tester,
      harness,
    ) async {
      final source = FakeImageSource();

      await openEditorWith(tester, harness, source);
      await chooseFromTheAddSheet(tester, 'Add image');

      check(source.galleryAsks).equals(1);
      check(find.text('This is not built yet.').evaluate()).isEmpty();
    });

    testWithHarness(
      'and a gallery the device refuses says so, and leaves the note alone',
      (tester, harness) async {
        final source = FakeImageSource(declines: true);

        await openEditorWith(tester, harness, source);
        await chooseFromTheAddSheet(tester, 'Add image');

        check(
          find.text('Access to your pictures was declined.').evaluate(),
        ).isNotEmpty();
        // Nothing was picked, so nothing was sealed and the note has no
        // collage above its title.
        check(find.byType(AttachmentGridView).evaluate()).isEmpty();
      },
    );

    testWithHarness('and a gallery the user backs out of says nothing at all', (
      tester,
      harness,
    ) async {
      final source = FakeImageSource();

      await openEditorWith(tester, harness, source);
      await chooseFromTheAddSheet(tester, 'Add image');

      check(find.byType(SnackBar).evaluate()).isEmpty();
      check(find.byType(AttachmentGridView).evaluate()).isEmpty();
    });

    testWithHarness(
      'Take photo opens the camera, not the placeholder',
      (tester, harness) async {
        final source = FakeImageSource();

        await openEditorWith(tester, harness, source);
        await chooseFromTheAddSheet(tester, 'Take photo');

        check(source.cameraAsks).equals(1);
        check(find.text('This is not built yet.').evaluate()).isEmpty();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWithHarness(
      'and a camera the device refuses says so',
      (tester, harness) async {
        final source = FakeImageSource(declines: true);

        await openEditorWith(tester, harness, source);
        await chooseFromTheAddSheet(tester, 'Take photo');

        check(find.text('Camera access was declined.').evaluate()).isNotEmpty();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWithHarness(
      'and a camera the user backs out of says nothing at all',
      (tester, harness) async {
        // Backing out of the camera is how most photographs are not taken.
        final source = FakeImageSource();

        await openEditorWith(tester, harness, source);
        await chooseFromTheAddSheet(tester, 'Take photo');

        check(find.byType(SnackBar).evaluate()).isEmpty();
        check(find.byType(AttachmentGridView).evaluate()).isEmpty();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWithHarness(
      'Take photo is offered where the platform has a camera',
      (tester, harness) async {
        await openEditorWith(tester, harness, FakeImageSource());
        await tester.tap(find.byTooltip('Add'));
        await tester.pumpAndSettle();

        check(addSheetEntries(tester)).contains('Take photo');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWithHarness(
      'and absent where it has none, rather than offered and failing',
      (tester, harness) async {
        // Absent rather than greyed: greying says "not on this note", and
        // there is no note on a Linux desktop that has a camera. Adding an
        // image still is: that one opens a file chooser.
        await openEditorWith(tester, harness, FakeImageSource());
        await tester.tap(find.byTooltip('Add'));
        await tester.pumpAndSettle();

        check(addSheetEntries(tester)).not((it) => it.contains('Take photo'));
        check(addSheetEntries(tester)).contains('Add image');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  });

  group('a note that refuses edits refuses the caret', () {
    /// A note titled `Groceries` whose body says `milk` and then `bread`.
    Future<Note> aNoteToRead(TestHarness harness) async {
      final note = await harness.noteService.createNote();
      final document = Document.blank();
      document.insert([0], [paragraphNode(text: 'milk')]);
      document.insert([1], [paragraphNode(text: 'bread')]);
      await harness.noteService.recordTransaction(
        noteId: note.id,
        documentJson: document.toJson(),
      );
      await harness.noteService.updateTitle(note.id, 'Groceries');
      return note;
    }

    EditorState bodyOf(WidgetTester tester) =>
        tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

    /// A note with a title and two lines of body, already trashed.
    Future<Note> aTrashedNote(TestHarness harness) async {
      final note = await aNoteToRead(harness);
      await harness.noteService.trash(note.id);
      return note;
    }

    /// The same note, frozen by sync instead.
    Future<Note> aFrozenNote(TestHarness harness) async {
      final note = await aNoteToRead(harness);
      await quarantineTheNote(harness, note.id);
      return note;
    }

    /// The controller behind the title, which is where its selection is.
    TextEditingController titleOf(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField).first).controller!;

    /// Taps the body's first word, the way a reader does.
    Future<void> tapTheBody(WidgetTester tester) async {
      await tester.tap(find.text('milk', findRichText: true));
      await tester.pumpAndSettle();
    }

    /// Selects a word of the title, the way a long press on one does.
    Future<void> longPressTheTitle(WidgetTester tester) async {
      await tester.longPressAt(
        tester.getTopLeft(find.text('Groceries')) + const Offset(8, 8),
      );
      await tester.pumpAndSettle();
    }

    /// Selects the body's first word, the way a long press does.
    Future<void> selectInTheBody(WidgetTester tester) async {
      unawaited(
        bodyOf(tester).updateSelectionWithReason(
          Selection.single(path: [0], startOffset: 0, endOffset: 4),
          reason: SelectionUpdateReason.uiEvent,
        ),
      );
      await tester.pumpAndSettle();
    }

    testWithHarness('a tap in a trashed note plants none', (
      tester,
      harness,
    ) async {
      final note = await aTrashedNote(harness);
      await openEditor(tester, harness, note.id);

      await tapTheBody(tester);

      check(caretIn(tester)).isNull();
    });

    testWithHarness('and the trash still says why the tap did nothing', (
      tester,
      harness,
    ) async {
      // The notice is a `Listener` on pointer-up that never reads the
      // selection, and taking the caret away must not take it with it.
      final note = await aTrashedNote(harness);
      await openEditor(tester, harness, note.id);

      await tapTheBody(tester);

      check(
        find.text('Notes in Trash cannot be edited.').evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('a tap in a note frozen by sync plants none either', (
      tester,
      harness,
    ) async {
      final note = await aFrozenNote(harness);
      await openEditor(tester, harness, note.id);

      await tapTheBody(tester);

      check(caretIn(tester)).isNull();
      check(
        find
            .text("You are seeing this device's own last version of this note.")
            .evaluate(),
      ).isNotEmpty();
    });

    testWithHarness('a run of the body still stands, and is what is kept', (
      tester,
      harness,
    ) async {
      // The line this task draws: the caret goes, the range stays, because
      // the range is how a trashed note's text leaves an Android device.
      final note = await aTrashedNote(harness);
      await openEditor(tester, harness, note.id);

      await selectInTheBody(tester);

      check(caretIn(tester)).isNotNull();
    });

    testWithHarness('and a caret re-tapped where it sat raises no popup', (
      tester,
      harness,
    ) async {
      // The one route a collapsed selection had to a popup, and the reason
      // this widget is wired outside the host: the host is asked what to
      // show after this has answered, and the answer is that there was
      // never a caret to re-tap.
      final note = await aTrashedNote(harness);
      await openEditor(tester, harness, note.id);
      final caret = Selection.collapsed(Position(path: [0], offset: 2));

      for (var tap = 0; tap < 2; tap++) {
        unawaited(
          bodyOf(tester).updateSelectionWithReason(
            caret,
            reason: SelectionUpdateReason.uiEvent,
          ),
        );
        await tester.pumpAndSettle();
      }

      check(find.byType(NoteSelectionMenu).evaluate()).isEmpty();
      check(caretIn(tester)).isNull();
    });

    testWithHarness('the title and the body cannot both hold a selection', (
      tester,
      harness,
    ) async {
      final note = await aTrashedNote(harness);
      await openEditor(tester, harness, note.id);
      await longPressTheTitle(tester);
      check(titleOf(tester).selection.isCollapsed).isFalse();

      await selectInTheBody(tester);

      check(titleOf(tester).selection.isCollapsed).isTrue();
      check(caretIn(tester)).isNotNull();
    });

    testWithHarness('and the title takes it back the same way', (
      tester,
      harness,
    ) async {
      // Driven the way `Select all` in the title's own popup drives it, and
      // deliberately not with a long press. The title rides in the editor's
      // `header`, so a press over it lands on the editor's gesture detector
      // as well, and both of AppFlowy's selection services clear the body
      // for a press that resolves to no node of their own — so a gesture
      // here would prove the package's reflex rather than the note's rule.
      // Select all, and Ctrl+A beside it, are the routes with no pointer
      // over the editor at all.
      final note = await aTrashedNote(harness);
      await openEditor(tester, harness, note.id);
      await selectInTheBody(tester);
      check(caretIn(tester)).isNotNull();

      titleOf(tester).selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 9,
      );
      await tester.pumpAndSettle();

      check(caretIn(tester)).isNull();
    });

    /// What the title still has drawn over it: its selection handles and
    /// its popup, each anchored to the field's own layer links.
    ///
    /// A [CompositedTransformFollower] in the root overlay is what one is,
    /// and on this screen there is nothing else that is one — the body's
    /// own selection is drawn by AppFlowy, and a test host builds its
    /// desktop service, which draws no handles at all.
    int drawnOverTheTitle(WidgetTester tester) => find
        .descendant(
          of: find.byType(Overlay),
          matching: find.byType(CompositedTransformFollower),
        )
        .evaluate()
        .length;

    testWithHarness('a run of the body takes the title\'s handles with it', (
      tester,
      harness,
    ) async {
      // Collapsing the title's selection is not enough: a focused field
      // always holds a valid selection, and a valid selection on a touch
      // platform always has a drag handle — so the collapsed handle stayed
      // over the title while the body held the note's only selection.
      final note = await aTrashedNote(harness);
      await openEditor(tester, harness, note.id);
      await longPressTheTitle(tester);
      check(drawnOverTheTitle(tester)).isGreaterThan(0);

      await selectInTheBody(tester);

      check(drawnOverTheTitle(tester)).equals(0);
    });

    testWithHarness(
      'and the hardware copy still reaches the body where there is one',
      (tester, harness) async {
        // What keeps the title's focus safe to take without asking which
        // platform this is: wherever the editor still has a keyboard
        // service, that service requests focus for itself for any selection
        // arriving as a `uiEvent`, so the unfocus is transient exactly where
        // it would otherwise take Ctrl+C down with it.
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return call.method == 'Clipboard.hasStrings'
                ? {'value': false}
                : null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        final note = await aTrashedNote(harness);
        await openEditor(tester, harness, note.id);
        await tester.tap(find.text('Groceries'));
        await tester.pumpAndSettle();

        await selectInTheBody(tester);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        check(copied).equals('milk');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWithHarness('a note this device may write is untouched', (
      tester,
      harness,
    ) async {
      final note = await aNoteToRead(harness);
      await openEditor(tester, harness, note.id);

      await tapTheBody(tester);

      check(caretIn(tester)).isNotNull();
    });

    testWithHarness('and a note frozen under a caret loses it', (
      tester,
      harness,
    ) async {
      final note = await aNoteToRead(harness);
      await openEditor(tester, harness, note.id);
      await tapTheBody(tester);
      check(caretIn(tester)).isNotNull();

      await quarantineTheNote(harness, note.id);
      await harness.syncModule.refreshStatus();
      await tester.pumpAndSettle();

      check(caretIn(tester)).isNull();
    });
  });

  group('what a selection in the note offers', () {
    /// A note whose body already holds [lines], one paragraph each.
    Future<Note> aNoteWhoseBodySays(
      TestHarness harness,
      List<String> lines, {
      String title = '',
    }) async {
      final note = await harness.noteService.createNote();
      final document = Document.blank();
      for (var line = 0; line < lines.length; line++) {
        document.insert([line], [paragraphNode(text: lines[line])]);
      }
      await harness.noteService.recordTransaction(
        noteId: note.id,
        documentJson: document.toJson(),
      );
      if (title.isNotEmpty) {
        await harness.noteService.updateTitle(note.id, title);
      }
      return note;
    }

    EditorState bodyOf(WidgetTester tester) =>
        tester.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

    /// The entries the popup that is up was built from, or an empty list
    /// when nothing is up.
    ///
    /// Read off the list handed to the framework rather than off the buttons
    /// it drew: anything that does not fit is folded into a `⋮`, so painted
    /// labels would measure the test's screen instead of the claim.
    List<ContextMenuButtonType> entriesUp(WidgetTester tester) {
      final toolbar = find.byType(AdaptiveTextSelectionToolbar);
      if (toolbar.evaluate().isEmpty) return [];
      return (tester
                  .widget<AdaptiveTextSelectionToolbar>(toolbar)
                  .buttonItems ??
              [])
          .map((item) => item.type)
          .toList();
    }

    /// Selects [length] characters from the start of body line [line], the
    /// way a long press on a word does.
    Future<void> selectInBody(WidgetTester tester, int line, int length) async {
      unawaited(
        bodyOf(tester).updateSelectionWithReason(
          Selection(
            start: Position(path: [line], offset: 0),
            end: Position(path: [line], offset: length),
          ),
          reason: SelectionUpdateReason.uiEvent,
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Answers `Clipboard.hasStrings` for every field on the screen, so the
    /// title and the body are asked the same question.
    void clipboardHolds(WidgetTester tester, {required bool something}) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.hasStrings' ? {'value': something} : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
    }

    testWithHarness('a run selected in the body raises the popup', (
      tester,
      harness,
    ) async {
      clipboardHolds(tester, something: false);
      final note = await aNoteWhoseBodySays(harness, ['milk', 'bread']);
      await openEditor(tester, harness, note.id);

      await selectInBody(tester, 0, 4);

      check(entriesUp(tester)).deepEquals([
        ContextMenuButtonType.cut,
        ContextMenuButtonType.copy,
        ContextMenuButtonType.share,
        ContextMenuButtonType.selectAll,
      ]);
    });

    testWithHarness('and collapsing the selection takes it away', (
      tester,
      harness,
    ) async {
      clipboardHolds(tester, something: false);
      final note = await aNoteWhoseBodySays(harness, ['milk', 'bread']);
      await openEditor(tester, harness, note.id);
      await selectInBody(tester, 0, 4);
      check(entriesUp(tester)).isNotEmpty();

      unawaited(
        bodyOf(tester).updateSelectionWithReason(
          Selection.collapsed(Position(path: [1], offset: 2)),
          reason: SelectionUpdateReason.uiEvent,
        ),
      );
      await tester.pumpAndSettle();

      // Placing a caret is not asking for anything, which is what a field
      // does too.
      check(entriesUp(tester)).isEmpty();
    });

    testWithHarness('a caret tapped where it already sits raises it', (
      tester,
      harness,
    ) async {
      // The second assignment of the same collapsed selection is the whole
      // signal there is: AppFlowy re-assigns it and marks it a `uiEvent`.
      clipboardHolds(tester, something: true);
      final note = await aNoteWhoseBodySays(harness, ['milk', 'bread']);
      await openEditor(tester, harness, note.id);
      final caret = Selection.collapsed(Position(path: [0], offset: 2));
      final body = bodyOf(tester);
      unawaited(
        body.updateSelectionWithReason(
          caret,
          reason: SelectionUpdateReason.uiEvent,
        ),
      );
      await tester.pumpAndSettle();
      check(entriesUp(tester)).isEmpty();

      unawaited(
        body.updateSelectionWithReason(
          caret,
          reason: SelectionUpdateReason.uiEvent,
        ),
      );
      await tester.pumpAndSettle();

      // Paste and select all, and neither cut nor copy: cut on a collapsed
      // selection would take the whole line.
      check(entriesUp(tester)).deepEquals([
        ContextMenuButtonType.paste,
        ContextMenuButtonType.selectAll,
      ]);
    });

    testWithHarness('scrolling the note takes the popup away', (
      tester,
      harness,
    ) async {
      clipboardHolds(tester, something: false);
      final note = await aNoteWhoseBodySays(harness, [
        for (var line = 0; line < 60; line++) 'line $line',
      ]);
      await openEditor(tester, harness, note.id);
      await selectInBody(tester, 0, 4);
      check(entriesUp(tester)).isNotEmpty();

      await tester.drag(find.byType(AppFlowyEditor), const Offset(0, -200));
      await tester.pumpAndSettle();

      // It is anchored to a rectangle on the screen, so a note moving under
      // it would leave it pointing at a line that has gone.
      check(entriesUp(tester)).isEmpty();
    });

    testWithHarness('a note in the trash offers copy and share, not cut', (
      tester,
      harness,
    ) async {
      clipboardHolds(tester, something: true);
      final note = await aNoteWhoseBodySays(harness, ['milk', 'bread']);
      await harness.noteService.trash(note.id);
      await openEditor(tester, harness, note.id);

      await selectInBody(tester, 0, 4);

      // The one way a trashed note's text gets off a phone: `B016` drops the
      // keyboard service there, and Ctrl+C with it.
      check(entriesUp(tester)).deepEquals([
        ContextMenuButtonType.copy,
        ContextMenuButtonType.share,
        ContextMenuButtonType.selectAll,
      ]);
    });

    testWithHarness('a right-click on a selection raises the same popup', (
      tester,
      harness,
    ) async {
      // AppFlowy picks its selection service off `dart:io`, so a test host
      // always gets the desktop one -- which is the host `contextMenuBuilder`
      // belongs to.
      clipboardHolds(tester, something: false);
      final note = await aNoteWhoseBodySays(harness, ['milk', 'bread']);
      await openEditor(tester, harness, note.id);
      unawaited(
        bodyOf(tester).updateSelectionWithReason(
          Selection(
            start: Position(path: [0], offset: 0),
            end: Position(path: [0], offset: 4),
          ),
          reason: SelectionUpdateReason.uiEvent,
        ),
      );
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('milk', findRichText: true)),
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(find.byType(NoteSelectionMenu).evaluate()).isNotEmpty();
    });

    testWithHarness('the title and the body raise the same entries', (
      tester,
      harness,
    ) async {
      // The claim, and not a list of expected buttons: both are built by
      // `EditableText.getEditableButtonItems`, so the two fields of one note
      // cannot drift apart without this failing.
      clipboardHolds(tester, something: true);
      final note = await aNoteWhoseBodySays(harness, [
        'milk',
        'bread',
      ], title: 'milk bread');
      await openEditor(tester, harness, note.id);

      // Driven the way a user reaches it, so the title's toolbar is the one
      // its own `TextField` puts up rather than one this test assembled.
      await tester.longPressAt(
        tester.getTopLeft(find.text('milk bread')) + const Offset(8, 8),
      );
      await tester.pumpAndSettle();
      final fromTheTitle = entriesUp(tester);
      check(fromTheTitle).isNotEmpty();

      // Showing the body's takes the title's down: one context menu app-wide
      // is the framework's own rule.
      await selectInBody(tester, 0, 4);

      check(entriesUp(tester)).deepEquals(fromTheTitle);
    });
  });
}
