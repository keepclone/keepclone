import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:keepclone/notes/domain/editor_session.dart';

void main() {
  late AppDatabase database;
  late SnapshotQueue snapshotQueue;
  late NoteRepository noteRepository;
  late LabelRepository labelRepository;
  late DocumentRepository documentRepository;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    snapshotQueue = SnapshotQueue(
      database,
      debounce: const Duration(milliseconds: 20),
    );
    noteRepository = NoteRepository(database, snapshotQueue);
    labelRepository = LabelRepository(
      database,
      snapshotQueue,
      SettingsRepository(
        database,
        snapshotQueue,
        recordIds: RecordIds.withPlaceholderMasterKey(),
      ),
    );
    documentRepository = DocumentRepository(database, snapshotQueue);
  });

  tearDown(() async {
    // `EditorSession.dispose()` fires its final flush without awaiting it,
    // so the queue has to be allowed to settle before the database goes
    // away -- otherwise that write lands on a closed connection.
    snapshotQueue.dispose();
    await pumpEventQueue();
    await database.close();
  });

  test('open() loads a fresh document with one empty paragraph for a brand '
      'new note', () async {
    final note = await noteRepository.createNote();
    final session = await EditorSession.open(
      noteId: note.id,
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      documentRepository: documentRepository,
    );
    addTearDown(session.dispose);

    // Seeded with one empty paragraph (not zero nodes) so there is
    // somewhere for a cursor to go; otherwise a brand new note has no
    // node to tap into and is effectively uneditable.
    check(session.editorState.document.root.children).length.equals(1);
    check(session.canUndo).isFalse();
    check(session.canRedo).isFalse();
  });

  test(
    'applying a transaction persists the document and queues a change',
    () async {
      final note = await noteRepository.createNote();
      final session = await EditorSession.open(
        noteId: note.id,
        noteRepository: noteRepository,
        labelRepository: labelRepository,
        documentRepository: documentRepository,
      );
      addTearDown(session.dispose);

      final editorState = session.editorState;
      final transaction = editorState.transaction
        ..insertNode([0], paragraphNode(text: 'hello'));
      await editorState.apply(transaction);

      final storedJson = await documentRepository.loadDocumentJson(note.id);
      check(storedJson).isNotNull().contains('hello');
      check(session.canUndo).isTrue();

      await documentRepository.flushPending(note.id);
      final queued = await database.select(database.recordSnapshots).get();
      check(queued).isNotEmpty();
    },
  );

  test('togglePinned updates the note and notifies listeners', () async {
    final note = await noteRepository.createNote();
    final session = await EditorSession.open(
      noteId: note.id,
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      documentRepository: documentRepository,
    );
    addTearDown(session.dispose);

    var notified = false;
    session.addListener(() => notified = true);
    await session.togglePinned();

    check(session.note.pinned).isTrue();
    check(notified).isTrue();
  });

  test('dispose() flushes any pending buffered document change', () async {
    final note = await noteRepository.createNote();
    final session = await EditorSession.open(
      noteId: note.id,
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      documentRepository: documentRepository,
    );

    final editorState = session.editorState;
    final transaction = editorState.transaction
      ..insertNode([0], paragraphNode(text: 'hello'));
    await editorState.apply(transaction);

    session.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    final queued = await database.select(database.recordSnapshots).get();
    check(queued).isNotEmpty();
  });
}
