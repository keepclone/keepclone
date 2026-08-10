import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';

import '../support/test_services.dart';

// Record ids are v4 UUIDs and `SnapshotQueue` asserts it, because an id
// shaped unlike its neighbours is a landmark on the server
// (`doc/security.md`). Named constants keep the tests readable without
// pretending an id can be spelled 'note-1'.
const noteOne = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late NoteService repository;

  const debounce = Duration(milliseconds: 20);

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: debounce);
    repository = TestServices(database, queue).notes;
  });

  tearDown(() async {
    // Cancel debounce timers before closing, or one fires against a database
    // that is already gone.
    queue.dispose();
    await database.close();
  });

  Map<String, Object?> documentWith(String text) => {
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': text},
            ],
          },
        },
      ],
    },
  };

  Future<void> givenNote(String noteId) async {
    final now = DateTime.now();
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(id: noteId, createdAt: now, updatedAt: now),
        );
  }

  test('the document row updates on every transaction', () async {
    await givenNote(noteOne);
    await repository.recordTransaction(
      noteId: noteOne,
      documentJson: documentWith('first'),
    );
    await repository.recordTransaction(
      noteId: noteOne,
      documentJson: documentWith('second'),
    );

    // No waiting for the debounce window: the `documents` row must never lag
    // behind what the user sees.
    check(
      await repository.loadDocumentJson(noteOne),
    ).isNotNull().contains('second');
  });

  test('flushPending queues immediately, without the debounce', () async {
    await givenNote(noteOne);
    await repository.recordTransaction(
      noteId: noteOne,
      documentJson: documentWith('unsaved'),
    );

    await repository.flushPending(noteOne);

    // Closing an editor must not lose an edit to a timer that never fired.
    check(
      await database.select(database.recordSnapshots).get(),
    ).length.equals(1);
  });

  test('flushPending with nothing buffered queues nothing', () async {
    await givenNote(noteOne);

    await repository.flushPending(noteOne);

    check(await database.select(database.recordSnapshots).get()).isEmpty();
  });
}
