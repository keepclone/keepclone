import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/notes/domain/labels_snapshot.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/domain/before_first_pull.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/settings/domain/settings_snapshot.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// A server that allocates sequences the way the real one does: one
/// contiguous counter per account, and a pull that hands back everything
/// after the cursor including the caller's own writes.
///
/// It also deduplicates on `clientChangeId` the way the real one does, which
/// is what makes replaying a push whose ack was lost testable here.
class _FakeServer implements SyncTransport {
  _FakeServer();

  final List<QueuedSnapshot> pushed = [];
  final List<RemoteSnapshot> log = [];
  final List<String> purged = [];
  final List<int> purgedSeqs = [];
  final List<String> calls = [];

  /// Makes the next push fail *after* storing, which is what losing an ack
  /// looks like from the client: the server kept the write, the client never
  /// heard so.
  bool failNextPush = false;

  final Map<String, int> _storedSeqByClientChangeId = {};
  int _nextSeq = 0;

  /// Simulates another device having written while we were away.
  void writeFromSibling(String noteId, NoteSnapshot snapshot) {
    log.add(
      RemoteSnapshot(
        seq: ++_nextSeq,
        recordId: noteId,
        deleted: false,
        contentJson: snapshot.encode(),
      ),
    );
  }

  /// Simulates a record of any kind already being on the server.
  void writeRecordFromSibling(String recordId, String contentJson) {
    log.add(
      RemoteSnapshot(
        seq: ++_nextSeq,
        recordId: recordId,
        deleted: false,
        contentJson: contentJson,
      ),
    );
  }

  void tombstoneFromSibling(String noteId) {
    log.add(RemoteSnapshot(seq: ++_nextSeq, recordId: noteId, deleted: true));
  }

  @override
  Future<PushAck> push(List<QueuedSnapshot> snapshots) async {
    calls.add('push');
    pushed.addAll(snapshots);

    final seqByClientChangeId = <String, int>{};
    int? firstSeq;
    int? lastSeq;
    for (final snapshot in snapshots) {
      final stored = _storedSeqByClientChangeId[snapshot.clientChangeId];
      if (stored != null) {
        // A replay: the server answers with where it already put it and
        // allocates nothing, so the ack reports no new range.
        seqByClientChangeId[snapshot.clientChangeId] = stored;
        continue;
      }

      final seq = ++_nextSeq;
      firstSeq ??= seq;
      lastSeq = seq;
      _storedSeqByClientChangeId[snapshot.clientChangeId] = seq;
      seqByClientChangeId[snapshot.clientChangeId] = seq;
      log.add(
        RemoteSnapshot(
          seq: seq,
          recordId: snapshot.recordId,
          deleted: false,
          contentJson: snapshot.contentJson,
        ),
      );
    }

    if (failNextPush) {
      failNextPush = false;
      throw StateError('the ack never made it back');
    }

    return PushAck(
      seqByClientChangeId: seqByClientChangeId,
      firstSeq: firstSeq,
      lastSeq: lastSeq,
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    calls.add('pull');
    final after = cursor.position;
    return PullResult(
      snapshots: log.where((s) => s.seq > after).toList(),
      nextCursor: SyncCursor(value: _nextSeq.toString()),
    );
  }

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async {
    calls.add('fetch');
    final newest = <String, RemoteSnapshot>{};
    for (final snapshot in log) {
      if (recordIds.contains(snapshot.recordId)) {
        newest[snapshot.recordId] = snapshot;
      }
    }
    return newest.values.toList();
  }

  @override
  Future<void> purgeRecord(String noteId) async {
    purged.add(noteId);
    log.removeWhere((s) => s.recordId == noteId);
    tombstoneFromSibling(noteId);
  }

  @override
  Future<void> purgeSnapshots(List<int> seqs) async {
    // The real server refuses to drop a record's newest version; asserting
    // that here is what makes a broken purge fail loudly in this test.
    for (final seq in seqs) {
      final row = log.firstWhere((s) => s.seq == seq);
      final newest = log
          .where((s) => s.recordId == row.recordId)
          .map((s) => s.seq)
          .reduce((a, b) => a > b ? a : b);
      if (seq == newest) {
        throw StateError('refused to purge the newest version of a record');
      }
    }
    purgedSeqs.addAll(seqs);
    log.removeWhere((s) => seqs.contains(s.seq));
  }
}

NoteSnapshot snapshotOf(String title, {DateTime? trashedAt}) {
  final now = DateTime.now();
  return NoteSnapshot(
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    trashedAt: trashedAt,
    document: {'text': title},
  );
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late RecordGateway gateway;
  late BeforeFirstPull beforeFirstPull;
  late Transactor transactor;
  late SettingsService settingsService;
  late LabelService labelService;
  late SyncRepository syncRepository;
  late _FakeServer server;
  late SyncEngine syncEngine;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    final services = TestServices(database, queue);
    gateway = services.gateway;
    beforeFirstPull = services.beforeFirstPull;
    transactor = services.transactor;
    settingsService = services.settings;
    labelService = services.labels;
    syncRepository = SyncRepository(database, deviceId: 'test-device');
    server = _FakeServer();
    syncEngine = SyncEngine(
      syncRepository: syncRepository,
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transport: server,
      transactor: services.transactor,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  var changeCounter = 0;

  Future<void> queueLocalSnapshot(String noteId, String title) async {
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: 'change-$noteId-${changeCounter++}',
            recordId: noteId,
            kind: RecordKind.note,
            contentJson: snapshotOf(title).encode(),
            createdAt: DateTime.now(),
          ),
        );
  }

  Future<NoteRow?> localNote(String noteId) => (database.select(
    database.notes,
  )..where((t) => t.id.equals(noteId))).getSingleOrNull();

  test('flush pulls before it pushes', () async {
    await queueLocalSnapshot('note-1', 'local');

    await syncEngine.flush();

    // Pushing first would ship a body assembled before the sibling's edits
    // were known, reverting them under last-write-wins.
    final syncCalls = server.calls.where((call) => call != 'fetch');
    check(syncCalls.first).equals('pull');
    check(syncCalls).contains('push');
  });

  test('a queued snapshot leaves the outbox once the push is acked', () async {
    await queueLocalSnapshot('note-1', 'local');
    check(await syncRepository.queuedSnapshots()).length.equals(1);

    await syncEngine.flush();

    check(server.pushed).length.equals(1);
    final rows = await database.select(database.recordSnapshots).get();
    check(rows).isEmpty();
  });

  test('a delivered snapshot is not pushed again', () async {
    await queueLocalSnapshot('note-1', 'local');
    await syncEngine.flush();
    await syncEngine.flush();

    check(server.pushed).length.equals(1);
  });

  test('a push whose ack was lost is replayed, not duplicated', () async {
    // Deleting the row before the ack would lose the change outright; this is
    // why the outbox deletes after it and leans on server-side idempotency.
    await queueLocalSnapshot('note-1', 'local');
    server.failNextPush = true;

    await check(syncEngine.flush()).throws<StateError>();

    check(await syncRepository.queuedSnapshots()).length.equals(1);

    await syncEngine.flush();

    check(server.pushed).length.equals(2);
    check(server.log.where((s) => s.recordId == 'note-1')).length.equals(1);
    check(await syncRepository.queuedSnapshots()).isEmpty();
  });

  test('flush is a no-op when there is nothing to sync', () async {
    await syncEngine.flush();

    check(server.pushed).isEmpty();
  });

  test('a sibling snapshot is applied to local state', () async {
    server.writeFromSibling('note-1', snapshotOf('from the laptop'));

    await syncEngine.flush();

    final note = await localNote('note-1');
    check(
      note,
    ).isNotNull().has((n) => n.title, 'title').equals('from the laptop');
    final document = await (database.select(
      database.documents,
    )..where((t) => t.noteId.equals('note-1'))).getSingleOrNull();
    check(document).isNotNull();
  });

  test('the cursor persists, so a restart does not replay history', () async {
    server.writeFromSibling('note-1', snapshotOf('one'));
    await syncEngine.flush();

    final restarted = SyncEngine(
      syncRepository: syncRepository,
      recordGateway: gateway,
      beforeFirstPull: beforeFirstPull,
      transport: server,
      transactor: transactor,
    );
    server.calls.clear();
    await restarted.flush();

    final pulls = await server.pull(await syncRepository.loadCursor());
    check(pulls.snapshots).isEmpty();
  });

  test(
    'a device does not re-apply its own snapshot after an interleave',
    () async {
      // A sibling writes first, so our push lands non-contiguously and we have
      // to pull our own row back rather than skipping it.
      server.writeFromSibling('note-2', snapshotOf('sibling'));
      await database
          .into(database.notes)
          .insert(
            NotesCompanion.insert(
              id: 'note-1',
              title: const Value('mine'),
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ),
          );
      await queueLocalSnapshot('note-1', 'mine');
      await syncEngine.flush();

      // Local state moved on after the push; a re-applied echo would revert it.
      await (database.update(database.notes)
            ..where((t) => t.id.equals('note-1')))
          .write(const NotesCompanion(title: Value('typed after pushing')));

      await syncEngine.flush();

      final note = await localNote('note-1');
      check(
        note,
      ).isNotNull().has((n) => n.title, 'title').equals('typed after pushing');
    },
  );

  test('a tombstone removes the note locally', () async {
    server.writeFromSibling('note-1', snapshotOf('doomed'));
    await syncEngine.flush();
    check(await localNote('note-1')).isNotNull();

    server.tombstoneFromSibling('note-1');
    await syncEngine.flush();

    check(await localNote('note-1')).isNull();
  });

  test(
    'an unreadable snapshot is skipped rather than stalling the loop',
    () async {
      server.writeRecordFromSibling('broken', 'not json at all');
      server.writeFromSibling('note-2', snapshotOf('fine'));

      await syncEngine.flush();

      check(await localNote('broken')).isNull();
      check(await localNote('note-2')).isNotNull();
    },
  );

  test('a note past its trash retention is purged server-side', () async {
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            trashedAt: Value(longAgo),
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );

    await syncEngine.flush();

    check(server.purged).deepEquals(['note-1']);
    check(await localNote('note-1')).isNull();
  });

  test('a trashed note within retention is left alone', () async {
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            trashedAt: Value(DateTime.now()),
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );

    await syncEngine.flush();

    check(server.purged).isEmpty();
    check(await localNote('note-1')).isNotNull();
  });

  test('retention runs from the trashing, not from the last edit', () async {
    // A note trashed long ago and written to since -- a label unlinked, or
    // the rewrite a label deleted for good forces -- is still due. Measured
    // from `updatedAt` it would get seven more days for a change nobody made
    // to it.
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            trashedAt: Value(longAgo),
            createdAt: longAgo,
            updatedAt: DateTime.now(),
          ),
        );

    await syncEngine.flush();

    check(server.purged).deepEquals(['note-1']);
  });

  test('a note trashed just now survives an old last edit', () async {
    // The other direction: a snapshot carries its writer's `updatedAt`, so a
    // note untouched for a month and trashed today would otherwise be purged
    // on the first sync that saw it -- without ever appearing in a trash view.
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            trashedAt: Value(DateTime.now()),
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );

    await syncEngine.flush();

    check(server.purged).isEmpty();
    check(await localNote('note-1')).isNotNull();
  });

  test('a live note is never past its retention', () async {
    // No stamp is how a live note is expressed, and a null never compares
    // less than the cutoff -- but the note this protects is one nobody
    // touched for a month, so it is worth pinning.
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );

    await syncEngine.flush();

    check(server.purged).isEmpty();
    check(await localNote('note-1')).isNotNull();
  });

  test(
    'purging drops queued snapshots that would resurrect the note',
    () async {
      final longAgo = DateTime.now().subtract(const Duration(days: 30));
      await database
          .into(database.notes)
          .insert(
            NotesCompanion.insert(
              id: 'note-1',
              trashedAt: Value(longAgo),
              createdAt: longAgo,
              updatedAt: longAgo,
            ),
          );
      await queueLocalSnapshot('note-1', 'stale edit');

      await syncEngine.flush();
      await syncEngine.flush();

      final queued = await syncRepository.queuedSnapshots();
      check(queued).isEmpty();
      check(await localNote('note-1')).isNull();
    },
  );

  test('a snapshot round-trips its payload unchanged', () async {
    final original = snapshotOf('Groceries');
    final payload = RecordPayload.decode(original.encode());
    final decoded = NoteSnapshot.fromJson(payload.json);

    check(payload.kind).equals(RecordKind.note);
    check(decoded.title).equals('Groceries');
    check(jsonEncode(decoded.document)).equals(jsonEncode(original.document));
  });

  test('pushing a labels record purges the version it replaced', () async {
    // Labels have no history requirement, so their steady state is one row.
    await labelService.create('work');
    await pumpEventQueue();
    await syncEngine.flush();

    await labelService.create('home');
    await pumpEventQueue();
    await syncEngine.flush();

    check(server.purgedSeqs).length.equals(1);
    check(server.log.where((s) => s.recordId != 'note-1')).length.equals(2);
  });

  test('a version a sibling pushed is purged once ours replaces it', () async {
    // The predecessor's seq is the one thing a purge needs, and a pull is the
    // only way this device learns a seq it did not write. Without tracking it
    // on the way in, the sibling's version would sit on the server until that
    // sibling happened to push again.
    // A v4 UUID because record ids are asserted to be one: an id shaped
    // unlike its neighbours is a landmark in a server-side dump.
    const labelsRecordId = '6f1c9d2a-3b4e-4a71-9c8d-0e5f2a7b6c31';
    const labelId = 'b2d7e4a0-9c1f-4e63-8a52-7d3c6f1b0e94';
    final entries = {
      labelId: ActiveLabel(
        id: labelId,
        name: 'work',
        updatedAt: DateTime.now(),
      ),
    };
    server.writeRecordFromSibling(
      labelsRecordId,
      LabelsSnapshot(entries).encode(),
    );

    await syncEngine.flush();
    final siblingSeq = server.log.single.seq;

    await labelService.create('home');
    await pumpEventQueue();
    await syncEngine.flush();

    check(server.purgedSeqs).deepEquals([siblingSeq]);
    check(
      server.log.where((s) => s.recordId == labelsRecordId),
    ).length.equals(1);
  });

  test('a note keeps every version it was pushed with', () async {
    await queueLocalSnapshot('note-1', 'first');
    await syncEngine.flush();
    await queueLocalSnapshot('note-1', 'second');
    await syncEngine.flush();

    check(server.purgedSeqs).isEmpty();
    check(server.log.where((s) => s.recordId == 'note-1')).length.equals(2);
  });

  test('bootstrap fetches settings, then the labels record it names', () async {
    // What a fresh device does before its first cursor scan: it can compute
    // the settings id, and the labels record id is inside it.
    const labelsRecordId = 'labels-record';
    server.writeRecordFromSibling(
      testRecordIds().settings,
      const SettingsSnapshot(labelsRecordId: labelsRecordId).encode(),
    );

    await syncEngine.flush();

    check(server.calls.take(2)).deepEquals(['fetch', 'fetch']);
    check(await settingsService.knownLabelsRecordId()).equals(labelsRecordId);
  });

  test('bootstrap runs once, not on every flush', () async {
    await syncEngine.flush();
    server.calls.clear();
    await syncEngine.flush();

    check(server.calls).not((it) => it.contains('fetch'));
  });
}
