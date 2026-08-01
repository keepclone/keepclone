import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/note_snapshot.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';

// Record ids are v4 UUIDs and `SnapshotQueue` asserts it, because an id
// shaped unlike its neighbours is a landmark on the server
// (`doc/security.md`). Named constants keep the tests readable without
// pretending an id can be spelled 'note-1'.
const noteOne = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
const noteTwo = '2c5f39cb-3fb2-4e4c-b4a6-dd3c8a0f2b02';
const labelsRecord = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';
const missingNote = '4e7b5bed-5bd4-4a6e-9c68-ff5eac2b4d04';

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;

  const debounce = Duration(milliseconds: 20);

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: debounce);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  Future<void> givenNote(
    String noteId, {
    String title = '',
    String? body,
  }) async {
    final now = DateTime.now();
    await database
        .into(database.notes)
        .insertOnConflictUpdate(
          NotesCompanion.insert(
            id: noteId,
            title: Value(title),
            createdAt: now,
            updatedAt: now,
          ),
        );
    if (body != null) {
      await database
          .into(database.documents)
          .insertOnConflictUpdate(
            DocumentsCompanion.insert(
              noteId: noteId,
              contentJson: jsonEncode({'text': body}),
              updatedAt: now,
            ),
          );
    }
  }

  Future<List<RecordSnapshotRow>> queued() =>
      database.select(database.recordSnapshots).get();

  Future<NoteSnapshot> queuedNote() async {
    final row = (await queued()).single;
    return NoteSnapshot.fromJson(RecordPayload.decode(row.contentJson).json);
  }

  test('rapid edits coalesce into one snapshot', () async {
    await givenNote(noteOne);
    for (var i = 0; i < 4; i++) {
      queue.scheduleNote(noteOne);
    }
    await Future<void>.delayed(debounce * 3);

    check(await queued()).length.equals(1);
  });

  test('a snapshot carries metadata and content together', () async {
    // The two domains stay separate locally but travel as one payload, so
    // whichever side triggered the queue, both must be in what goes out.
    await givenNote(noteOne, title: 'Groceries', body: 'milk');
    queue.scheduleNote(noteOne);
    await queue.flush(noteOne);

    final snapshot = await queuedNote();
    check(snapshot.title).equals('Groceries');
    check(snapshot.document).isNotNull();
  });

  test(
    'the payload is assembled at flush time, not at schedule time',
    () async {
      await givenNote(noteOne, title: 'draft');
      queue.scheduleNote(noteOne);
      await givenNote(noteOne, title: 'final');
      await Future<void>.delayed(debounce * 3);

      // Otherwise a title edit scheduled before a body edit would ship a stale
      // body alongside it.
      check((await queuedNote()).title).equals('final');
    },
  );

  test('edits to different notes queue separately', () async {
    await givenNote(noteOne);
    await givenNote(noteTwo);
    queue.scheduleNote(noteOne);
    queue.scheduleNote(noteTwo);
    await Future<void>.delayed(debounce * 3);

    check(
      (await queued()).map((r) => r.recordId).toSet(),
    ).deepEquals({noteOne, noteTwo});
  });

  test('each snapshot gets its own client change id', () async {
    await givenNote(noteOne);
    queue.scheduleNote(noteOne);
    await queue.flush(noteOne);
    queue.scheduleNote(noteOne);
    await queue.flush(noteOne);

    // The server keys idempotency on this, so a repeat would silently drop
    // the second version.
    final ids = (await queued()).map((r) => r.clientChangeId).toSet();
    check(ids).length.equals(2);
  });

  test('a note deleted before the flush queues nothing', () async {
    queue.scheduleNote(missingNote);
    await Future<void>.delayed(debounce * 3);

    check(await queued()).isEmpty();
  });

  test('flushing a note with nothing outstanding queues nothing', () async {
    // Opening and closing a note without touching it must not deposit a
    // version identical to the one before it.
    await givenNote(noteOne, title: 'untouched');

    await queue.flush(noteOne);

    check(await queued()).isEmpty();
  });

  test('a queued record says which kind it is', () async {
    // Nothing on the wire says what a record holds, so the kind is carried
    // locally too: the push path needs it to know which predecessors go.
    await givenNote(noteOne);
    queue.scheduleNote(noteOne);
    await queue.flush(noteOne);
    queue.scheduleLabels(labelsRecord);
    await queue.flush(labelsRecord);

    check(
      (await queued()).map((r) => r.kind),
    ).deepEquals([RecordKind.note, RecordKind.labels]);
  });

  test('dispose drops pending work without writing it', () async {
    await givenNote(noteOne);
    queue.scheduleNote(noteOne);
    queue.dispose();
    await Future<void>.delayed(debounce * 3);

    check(await queued()).isEmpty();
  });
}
