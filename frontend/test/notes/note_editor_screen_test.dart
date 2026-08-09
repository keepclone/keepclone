import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:provider/provider.dart';

import '../support/test_harness.dart';

/// A repository that holds the note load open until the test releases it.
///
/// Everything else is the real thing: only the one await the editor blocks
/// on is under the test's control, so "the screen was popped while the
/// session was still opening" becomes a state a test can actually be in.
class PendingNoteRepository extends NoteRepository {
  PendingNoteRepository(super.database, super.snapshots);

  final Completer<Note?> _load = Completer<Note?>();

  @override
  Future<Note?> getNote(String id) => _load.future;

  void completeLoad(Note note) => _load.complete(note);
}

/// Records the flush an [EditorSession] performs as it is disposed.
///
/// A session disposed after its screen is gone leaves nothing else behind to
/// look at -- no widget, no listener, no row. This flush is the one visible
/// sign that it was disposed at all.
class FlushRecordingDocumentRepository extends DocumentRepository {
  FlushRecordingDocumentRepository(super.database, super.snapshots);

  final List<String> flushedNoteIds = [];

  @override
  Future<void> flushPending(String noteId) {
    flushedNoteIds.add(noteId);
    return super.flushPending(noteId);
  }
}

void main() {
  testWidgets('typing a title persists it through the repository', (
    tester,
  ) async {
    final harness = TestHarness();
    final note = await harness.noteRepository.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'My Title');
    await tester.pumpAndSettle();

    final updated = await harness.noteRepository.getNote(note.id);
    check(updated).isNotNull().has((n) => n.title, 'title').equals('My Title');

    await tearDownHarness(tester, harness);
  });

  testWidgets('tapping the pin action toggles the note', (tester) async {
    final harness = TestHarness();
    final note = await harness.noteRepository.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.push_pin_outlined));
    await tester.pumpAndSettle();

    final updated = await harness.noteRepository.getNote(note.id);
    check(updated).isNotNull().has((n) => n.pinned, 'pinned').isTrue();
    check(find.byIcon(Icons.push_pin).evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('popping the editor while the session is still opening', (
    tester,
  ) async {
    final harness = TestHarness();
    final note = await harness.noteRepository.createNote();
    final pending = PendingNoteRepository(
      harness.database,
      harness.snapshotQueue,
    );
    final documents = FlushRecordingDocumentRepository(
      harness.database,
      harness.snapshotQueue,
    );

    await tester.pumpWidget(
      harness.wrap(
        MultiProvider(
          providers: [
            Provider<NoteRepository>.value(value: pending),
            Provider<DocumentRepository>.value(value: documents),
          ],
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
      documents.flushedNoteIds,
      because: 'the session that arrived too late has to be disposed here',
    ).deepEquals([note.id]);

    await tearDownHarness(tester, harness);
  });
}
