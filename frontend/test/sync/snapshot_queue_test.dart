import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/util/name_order.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import '../support/test_services.dart';

// Record ids are v4 UUIDs and `SnapshotQueue` refuses anything else, because
// an id shaped unlike its neighbours is a landmark on the server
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
    // A queue asks a gateway for the payload when a record goes quiet, so one
    // has to be carrying it. These tests are about the debounce and the
    // durable row; what a record *says* belongs to its own feature's tests.
    TestServices(database, queue);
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
            rank: 'n',
            id: noteId,
            title: Value(title),
            titleFolded: foldName(title),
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
      await queue.markDirty(noteOne, RecordKind.note);
    }
    await Future<void>.delayed(debounce * 3);

    check(await queued()).length.equals(1);
  });

  test('a snapshot carries metadata and content together', () async {
    // The two domains stay separate locally but travel as one payload, so
    // whichever side triggered the queue, both must be in what goes out.
    await givenNote(noteOne, title: 'Groceries', body: 'milk');
    await queue.markDirty(noteOne, RecordKind.note);
    await queue.flush(noteOne);

    final snapshot = await queuedNote();
    check(snapshot.title).equals('Groceries');
    check(snapshot.document).isNotNull();
  });

  test(
    'the payload is assembled at flush time, not at schedule time',
    () async {
      await givenNote(noteOne, title: 'draft');
      await queue.markDirty(noteOne, RecordKind.note);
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
    await queue.markDirty(noteOne, RecordKind.note);
    await queue.markDirty(noteTwo, RecordKind.note);
    await Future<void>.delayed(debounce * 3);

    check(
      (await queued()).map((r) => r.recordId).toSet(),
    ).deepEquals({noteOne, noteTwo});
  });

  test('each snapshot gets its own client change id', () async {
    await givenNote(noteOne);
    await queue.markDirty(noteOne, RecordKind.note);
    await queue.flush(noteOne);
    await queue.markDirty(noteOne, RecordKind.note);
    await queue.flush(noteOne);

    // The server keys idempotency on this, so a repeat would silently drop
    // the second version.
    final ids = (await queued()).map((r) => r.clientChangeId).toSet();
    check(ids).length.equals(2);
  });

  test('a note deleted before the flush queues nothing', () async {
    await queue.markDirty(missingNote, RecordKind.note);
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
    await queue.markDirty(noteOne, RecordKind.note);
    await queue.flush(noteOne);
    await queue.markDirty(labelsRecord, RecordKind.labels);
    await queue.flush(labelsRecord);

    check(
      (await queued()).map((r) => r.kind),
    ).deepEquals([RecordKind.note, RecordKind.labels]);
  });

  test('dispose drops pending work without writing it', () async {
    await givenNote(noteOne);
    await queue.markDirty(noteOne, RecordKind.note);
    queue.dispose();
    await Future<void>.delayed(debounce * 3);

    check(await queued()).isEmpty();
  });

  group('what this device is still holding', () {
    // A closing browser tab is asked inside a synchronous handler, so what
    // it asks cannot be a query
    // (`doc/adr/0037-web-is-a-supported-target.md` r5).

    test('an edit inside the debounce window is unqueued work', () async {
      queue.debounceWith(() => const Duration(hours: 1));
      await givenNote(noteOne);
      check(queue.hasUnqueuedEdits).isFalse();

      await queue.markDirty(noteOne, RecordKind.note);

      check(queue.hasUnqueuedEdits).isTrue();

      await queue.flush(noteOne);

      check(queue.hasUnqueuedEdits).isFalse();
      check(await queued()).length.equals(1);
    });

    test('and so is a snapshot being written, which is not buffered', () async {
      // `flush` takes the record out of the buffer before it assembles, so
      // a buffer-only answer goes quiet for the whole of the write that
      // follows -- which is where closing an editor puts the app.
      final assembling = Completer<Map<String, Object?>>();
      queue.debounceWith(() => const Duration(hours: 1));
      queue.assembleWith((recordId, kind) => assembling.future);
      await givenNote(noteOne);
      await queue.markDirty(noteOne, RecordKind.note);

      final writing = queue.flush(noteOne);
      await pumpEventQueue();

      check(queue.isScheduled(noteOne)).isFalse();
      check(queue.hasUnqueuedEdits).isTrue();

      assembling.complete({'title': 'written'});
      await writing;

      check(queue.hasUnqueuedEdits).isFalse();
      check(await queued()).length.equals(1);
    });
  });

  group('what the queue tells whoever is watching it', () {
    // Installed the way the assembler and the cadence are, and for the same
    // reason: this queue outlives every module. `SyncModule` installs a
    // status refresh — the outbox depth is a fact the sync surface shows,
    // and until this hook existed nothing told it a row had appeared.

    test('a committed row is announced once', () async {
      var announced = 0;
      queue.onQueuedWith(() => announced++);
      await givenNote(noteOne);

      await queue.markDirty(noteOne, RecordKind.note);
      await queue.flush(noteOne);

      check(announced).equals(1);
      check(await queued()).length.equals(1);
    });

    test('a flush that writes nothing announces nothing', () async {
      // Otherwise every editor closing on an untouched note would spend a
      // read on an outbox that has not moved.
      var announced = 0;
      queue.onQueuedWith(() => announced++);
      await givenNote(noteOne, title: 'untouched');

      await queue.flush(noteOne);
      await queue.markDirty(missingNote, RecordKind.note);
      await queue.flush(missingNote);

      check(announced).equals(0);
    });

    test('the debounce firing on its own announces the row too', () async {
      // The reported defect: an edit that queues itself is the case where
      // nobody is around to ask for a refresh.
      var announced = 0;
      queue.onQueuedWith(() => announced++);
      await givenNote(noteOne);

      await queue.markDirty(noteOne, RecordKind.note);
      await Future<void>.delayed(debounce * 3);

      check(announced).equals(1);
    });
  });

  test('a schedule commits with the write that caused it, or not at '
      'all', () async {
    // A schedule is a promise to push something that was written. A write
    // that rolled back was not, so the promise must go with it.
    await givenNote(noteOne);

    await check(
      database.transaction(() async {
        await queue.markDirty(noteOne, RecordKind.note);
        throw StateError('the write this schedule belongs to failed');
      }),
    ).throws<StateError>();
    queue.dispose();

    check(await database.select(database.scheduledSnapshots).get()).isEmpty();
  });

  group('the cadence the account sets', () {
    /// The queue is built in `main.dart`, before any module exists, so the
    /// cadence is installed afterwards the way the assembler is
    /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
    test('an installed cadence is what a record waits out', () async {
      queue.debounceWith(() => const Duration(minutes: 5));
      await givenNote(noteOne);

      await queue.markDirty(noteOne, RecordKind.note);
      await Future<void>.delayed(debounce * 3);

      // The constructor's twenty milliseconds have long passed; the installed
      // window has not.
      check(await queued()).isEmpty();
    });

    test('a changed cadence is read at the next record, not held', () async {
      var cadence = const Duration(minutes: 5);
      queue.debounceWith(() => cadence);
      await givenNote(noteOne);
      await givenNote(noteTwo);
      await queue.markDirty(noteOne, RecordKind.note);

      cadence = debounce;
      await queue.markDirty(noteTwo, RecordKind.note);
      await Future<void>.delayed(debounce * 3);

      // The second record waits out the new window. The first keeps the timer
      // it was armed with, rather than having its window shortened under it.
      check((await queued()).map((row) => row.recordId)).deepEquals([noteTwo]);
    });
  });

  group('surviving a process that ends', () {
    /// The next launch: a fresh queue over the same database, with the
    /// previous one's in-memory buffer gone the way a killed process takes
    /// it.
    SnapshotQueue restart() {
      queue.dispose();
      queue = SnapshotQueue(database, debounce: debounce);
      TestServices(database, queue);
      return queue;
    }

    test('an edit killed inside the debounce window is taken at the '
        'next start', () async {
      await givenNote(noteOne, title: 'written but never queued');
      await queue.markDirty(noteOne, RecordKind.note);

      await restart().resumeScheduled();

      check((await queuedNote()).title).equals('written but never queued');
    });

    test('a snapshot already taken is not taken again', () async {
      // Every version of a note is retained, so a launch that re-queued
      // settled notes would fill the user's history with edits nobody made.
      await givenNote(noteOne);
      await queue.markDirty(noteOne, RecordKind.note);
      await queue.flush(noteOne);

      await restart().resumeScheduled();

      check(await queued()).length.equals(1);
    });

    test('a record of any kind is recovered, not only a note', () async {
      await queue.markDirty(labelsRecord, RecordKind.labels);

      await restart().resumeScheduled();

      check((await queued()).single.kind).equals(RecordKind.labels);
    });

    test('a note deleted before the next start is forgotten', () async {
      // Nothing left to say, and nothing left to keep asking about.
      await queue.markDirty(missingNote, RecordKind.note);

      await restart().resumeScheduled();

      check(await queued()).isEmpty();
      check(await database.select(database.scheduledSnapshots).get()).isEmpty();
    });

    test(
      'one row that cannot be recovered leaves the rest recovered',
      () async {
        // A row an older build wrote under an id today's rules refuse. It
        // fails on its own, and the recovery of everything behind it must not
        // fail with it (`doc/adr/0028-outbox-gate.md` §7).
        await database
            .into(database.scheduledSnapshots)
            .insert(
              ScheduledSnapshotsCompanion.insert(
                recordId: 'legacy-id-shape',
                kind: RecordKind.note,
              ),
            );
        await givenNote(noteOne, title: 'recovered anyway');
        await queue.markDirty(noteOne, RecordKind.note);

        await restart().resumeScheduled();

        check((await queuedNote()).title).equals('recovered anyway');
      },
    );

    test('a resumed snapshot says what the note is now, not what it was '
        'when it was scheduled', () async {
      await givenNote(noteOne, title: 'draft');
      await queue.markDirty(noteOne, RecordKind.note);
      final resumed = restart();
      await givenNote(noteOne, title: 'edited while nothing was watching');

      await resumed.resumeScheduled();

      check(
        (await queuedNote()).title,
      ).equals('edited while nothing was watching');
    });
  });

  group('stopped for a sign-out', () {
    // Signing out empties the database once every writer has stopped, so a
    // stopped queue must write nothing of its own until it is reopened --
    // and must not complete its stop while a row is still on its way.

    test('a buffered edit is dropped, and its debounce writes '
        'nothing', () async {
      await givenNote(noteOne);
      await queue.markDirty(noteOne, RecordKind.note);

      await queue.stop();
      await Future<void>.delayed(debounce * 3);
      await queue.flush(noteOne);
      await queue.flushAll();

      check(await queued()).isEmpty();
      check(queue.isScheduled(noteOne)).isFalse();
    });

    test('an edit marked while stopped keeps its promise and buffers '
        'nothing', () async {
      // A domain's write and its promise commit together, so the row lands
      // in the same transaction and the clear removes both.
      await givenNote(noteOne);
      await queue.stop();

      await queue.markDirty(noteOne, RecordKind.note);
      await Future<void>.delayed(debounce * 3);

      check(queue.isScheduled(noteOne)).isFalse();
      check(await queued()).isEmpty();
      check(
        await database.select(database.scheduledSnapshots).get(),
      ).length.equals(1);
    });

    test('resuming what a process left behind writes nothing', () async {
      await givenNote(noteOne);
      await queue.markDirty(noteOne, RecordKind.note);
      queue.dispose();
      queue = SnapshotQueue(database, debounce: debounce);
      TestServices(database, queue);

      await queue.stop();
      await queue.resumeScheduled();

      check(await queued()).isEmpty();
    });

    test('the stop waits for a snapshot already being taken', () async {
      await givenNote(noteOne);
      final assembling = Completer<void>();
      final assembled = Completer<void>();
      queue.assembleWith((recordId, kind) async {
        assembled.complete();
        await assembling.future;
        return {'kind': kind.wireName};
      });
      await queue.markDirty(noteOne, RecordKind.note);
      final taking = queue.flush(noteOne);
      await assembled.future;

      var stopped = false;
      final stopping = queue.stop().then((_) => stopped = true);
      await pumpEventQueue();
      check(stopped).isFalse();

      assembling.complete();
      await stopping;

      // Written before the stop completed, which is before a sign-out
      // clears.
      check(await queued()).length.equals(1);
      await taking;
    });

    test('a snapshot that fails while the stop waits does not fail the '
        'stop', () async {
      final assembling = Completer<void>();
      queue.assembleWith((recordId, kind) async {
        await assembling.future;
        throw StateError('no handler could assemble it');
      });
      await queue.markDirty(noteOne, RecordKind.note);
      // The failure is the flush's caller's, and it is listened for there.
      final failing = check(queue.flush(noteOne)).throws<StateError>();
      final stopping = queue.stop();

      assembling.complete();

      await stopping;
      await failing;
    });

    test('reopened, it buffers and writes again', () async {
      await givenNote(noteOne);
      await queue.stop();

      queue.reopen();
      await queue.markDirty(noteOne, RecordKind.note);
      await Future<void>.delayed(debounce * 3);

      check(await queued()).length.equals(1);
    });
  });
}
