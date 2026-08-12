import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:provider/provider.dart';

import '../support/test_harness.dart';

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
  testWidgets('typing a title persists it through the service', (tester) async {
    final harness = TestHarness();
    final note = await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'My Title');
    await tester.pumpAndSettle();

    final updated = await harness.noteService.getNote(note.id);
    check(updated).isNotNull().has((n) => n.title, 'title').equals('My Title');

    await tearDownHarness(tester, harness);
  });

  testWidgets('tapping the pin action toggles the note', (tester) async {
    final harness = TestHarness();
    final note = await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.push_pin_outlined));
    await tester.pumpAndSettle();

    final updated = await harness.noteService.getNote(note.id);
    check(updated).isNotNull().has((n) => n.pinned, 'pinned').isTrue();
    check(find.byIcon(Icons.push_pin).evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('popping the editor while the session is still opening', (
    tester,
  ) async {
    final harness = TestHarness();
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

    await tearDownHarness(tester, harness);
  });

  testWidgets('the editor finds its services on a pushed route', (
    tester,
  ) async {
    final harness = TestHarness();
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

    await tearDownHarness(tester, harness);
  });
}
